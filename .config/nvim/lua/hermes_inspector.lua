-- История Hermes живёт только в памяти текущего сеанса Neovim.
local M, api = {}, vim.api
-- Порядок обхода клавишей Tab и названия разделов окна.
local kinds = { "network", "redux", "zustand", "components" }
local titles = { network = "Network", redux = "Redux", zustand = "Zustand", components = "Components" }

-- Каждое подключение начинает с собственных списков событий и дерева React.
local function empty()
    return { network = {}, redux = {}, zustand = {}, components = {} }
end

-- Состояние подключения отделено от окна, которое можно закрыть и открыть повторно.
local data, capabilities, network_index = empty(), {}, {}
local stream, target, lost, auto_win
local win, buf, current, detail, visible, timer
local render
local ns = api.nvim_create_namespace("hermes_inspector")

-- Палитра вкладок, счётчиков, фильтра и состояния связи для RGB и 256-цветных терминалов.
local function highlights()
    api.nvim_set_hl(0, "HermesBrand", { fg = "#b4befe", ctermfg = 147, bold = true })
    api.nvim_set_hl(0, "HermesTab", { fg = "#cdd6f4", bg = "#313244", ctermfg = 189, ctermbg = 236, nocombine = true })
    api.nvim_set_hl(0, "HermesCount", { fg = "#9399b2", bg = "#313244", ctermfg = 246, ctermbg = 236, nocombine = true })
    api.nvim_set_hl(0, "HermesSelected", { fg = "#11111b", bg = "#b4befe", ctermfg = 0, ctermbg = 147, bold = true })
    api.nvim_set_hl(0, "HermesSelectedCount", { fg = "#45475a", bg = "#b4befe", ctermfg = 238, ctermbg = 147, nocombine = true })
    api.nvim_set_hl(0, "HermesFilter", { fg = "#fab387", ctermfg = 216, bold = true })
    api.nvim_set_hl(0, "HermesQuery", { fg = "#f5e0dc", ctermfg = 224, italic = true, nocombine = true })
    api.nvim_set_hl(0, "HermesCountText", { fg = "#a6adc8", ctermfg = 146, nocombine = true })
    api.nvim_set_hl(0, "HermesHints", { fg = "#82889a", ctermfg = 245, nocombine = true })
    api.nvim_set_hl(0, "HermesHintKey", { fg = "#82889a", ctermfg = 245, bold = true, italic = true, nocombine = true })
    api.nvim_set_hl(0, "HermesLive", { fg = "#a6e3a1", ctermfg = 114, bold = true })
    api.nvim_set_hl(0, "HermesOffline", { fg = "#f38ba8", ctermfg = 210, bold = true })
    api.nvim_set_hl(0, "HermesDropped", { fg = "#f9e2af", ctermfg = 222, bold = true })
end
-- Восстанавливаем цвета при загрузке модуля и после смены темы.
highlights()
api.nvim_create_autocmd("ColorScheme", {
    group = api.nvim_create_augroup("HermesInspectorColors", { clear = true }),
    callback = highlights,
})

-- Проверяем и окно, и буфер перед отложенным обновлением интерфейса.
local function valid()
    return win and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf
end

-- Отображаем время события в местном часовом поясе с точностью до миллисекунд.
local function stamp(item)
    return os.date("%H:%M:%S", math.floor(item.time / 1000)) .. (".%03d"):format(item.time % 1000)
end

-- Ошибка транспорта важнее HTTP-кода, многоточие обозначает незавершённый запрос.
local function status(row)
    return row.error or tostring(row.status or "…")
end

local list_height, body

-- Сначала смотрим в кэш. Клавиша b запрашивает свежие данные у подключённого моста.
local function read_body(reload)
    if not detail or current ~= "network" then return end
    if detail.preview and (not reload or not stream) then body = detail.preview; return end
    body = { text = stream and "Loading…" or "Disconnected. Open while attached to load the body." }
    if stream and not pcall(stream.write, stream, "body " .. detail.id .. "\n") then
        body.text = "Hermes is disconnected"
    end
end

-- Номера строк связывают поля с последним снимком компонента React.
local react_status, field_lines = nil, {}

-- Передаём идентификатор компонента и ревизию, чтобы изменения попали в нужный снимок.
local function react(action, item, slot, value)
    if not stream then
        react_status = "Attach to Hermes to inspect React components."
        return
    end
    local msg = { action = action, id = item and item.id, revision = item and item.revision, slot = slot, value = value }
    local ok = pcall(stream.write, stream, "react " .. vim.json.encode(msg) .. "\n")
    react_status = ok and (action == "edit" and "Verifying change…" or "Loading…") or "Disconnected"
end

-- Группируем поля по разделам и помечаем доступные для правки значения.
local function component_info(item)
    field_lines = {}
    local lines, headings = { item.name .. "    " .. item.type .. "    #" .. item.id,
        react_status or "Snapshot    e  Edit marked values    r  Refresh" }, {}
    local section
    for _, field in ipairs(item.fields or {}) do
        if field.section ~= section then
            section = field.section
            table.insert(lines, "")
            table.insert(lines, section)
            headings[#lines] = true
        end
        local prefix = field.slot and "  ✎  " or "     "
        table.insert(lines, prefix .. string.rep("  ", field.level) .. field.label .. "    " .. field.display)
        field_lines[#lines] = field
    end
    if item.fields and #item.fields == 0 then table.insert(lines, "    No props or local state.") end
    return lines, headings
end

-- Разрешаем менять только отмеченные поля текущего компонента при активной связи.
local function edit_field()
    if current ~= "components" or not detail then return end
    if not stream then return vim.notify("Hermes is disconnected") end
    local field = field_lines[api.nvim_win_get_cursor(win)[1]]
    if not field or not field.slot then return vim.notify("Choose a value marked ✎") end
    local selected, revision, proc = detail, detail.revision, stream
    local prompt = field.label .. " (" .. field.format .. ")  " .. field.display .. "  →  "
    -- За время ввода могли измениться подключение, компонент или версия данных.
    vim.ui.input({ prompt = prompt }, function(text)
        if not text or text == "" or not valid() or selected ~= detail or proc ~= stream or revision ~= selected.revision then return end
        local value = text
        if field.format ~= "string" or text:match('^".*"$') then
            local ok, decoded = pcall(vim.json.decode, text)
            if not ok or type(decoded) ~= field.format then
                return vim.notify("Expected " .. field.format, vim.log.levels.WARN)
            end
            value = decoded
        end
        react("edit", selected, field.slot, value)
        render()
    end)
end

-- Готовим строки карточки и номера заголовков для подсветки.
local function describe(item)
    if current == "components" then return component_info(item) end
    local lines, headings = {}, {}

    -- Добавляем все строки раздела по одной, не создавая вторую копию списка.
    local function section(title, content)
        if not content or content == "" then return end
        table.insert(lines, "")
        table.insert(lines, title)
        headings[#lines] = true
        for line in vim.gsplit(content, "\n", { plain = true }) do
            lines[#lines + 1] = line
        end
    end

    -- Сортируем имена HTTP-заголовков, чтобы порядок был одинаков при каждом открытии.
    local function headers(title, values)
        if not values or not next(values) then
            section(title, "  (no headers reported by the runtime)")
            return
        end
        local entries = {}
        local names = vim.tbl_keys(values)
        table.sort(names)
        for _, name in ipairs(names) do
            table.insert(entries, "  " .. name .. ": " .. values[name])
        end
        section(title, table.concat(entries, "\n"))
    end
    if current == "network" then
        lines[1] = item.method .. "   " .. item.url
        lines[2] = ("%s    HTTP %s %s    %s ms    %s bytes    %s"):format(
            stamp(item), status(item), item.statusText or "", item.ms or "…", body.bodyBytes or item.size or "…", item.mime or "")
        section("Query parameters", body.query)
        headers("Request headers", item.request)
        section("Request body", body.payload)
        headers("Response headers", item.response)
        section("Response body", body.text)
    else
        lines[1] = stamp(item) .. "    " .. (item.store or "") .. "   " .. item.type
        section(current == "redux" and "Action" or "Changes", item.text)
    end
    return lines, headings
end

-- Форматируем краткую строку для списка и поиска. Ограничиваем отступ глубоких деревьев.
local function format_row(item)
    if item.kind == "components" then
        local prefix = string.rep("  ", math.min(item.depth, 28))
        return prefix .. "• " .. item.name .. "    " .. item.type .. "  #" .. item.id
    end
    if item.kind == "network" then
        local duration = item.ms and (item.ms .. " ms") or ""
        return ("%s   %-7s  %-8s  %8s   %s"):format(stamp(item), item.method, status(item), duration, item.url)
    end
    return ("%s   %s%s"):format(stamp(item), item.store and (item.store .. "   ") or "", item.type)
end

-- Поиск и повторная отрисовка используют одну и ту же готовую строку.
local function row(item)
    if not item.summary then item.summary = format_row(item) end
    return item.summary
end

-- У каждой вкладки свой фильтр. За один раз запрашиваем только одно отсутствующее тело ответа.
local filters, pending = {}, nil

-- Ищем буквальную подстроку без учёта регистра, включая кириллицу.
local function contains(f, text)
    return text and vim.fn.tolower(text):find(f.needle, 1, true) ~= nil
end

-- Проверяем сводку и заголовки до загрузки полного ответа по сети.
local function matches(f, item, preview)
    if contains(f, row(item)) or contains(f, item.text) or contains(f, item.statusText) then return true end
    if item.kind ~= "network" then return false end
    for _, values in ipairs({ item.request or {}, item.response or {} }) do
        for key, value in pairs(values) do
            if contains(f, key .. ": " .. value) then return true end
        end
    end
    if preview then
        return contains(f, preview.query) or contains(f, preview.payload) or contains(f, preview.text) or false
    end
    return nil -- Решение откладываем до чтения ответа.
end

-- Сохраняем результаты проверки до смены фильтра или удаления события из истории.
local function filtered()
    local f, rows = filters[current], data[current]
    if not f then return rows end
    local result = {}
    for _, item in ipairs(rows) do
        local hit = f.hits[item]
        if hit == nil then
            hit = matches(f, item, item.preview)
            f.hits[item] = hit
            if hit == nil and item.finished and stream and not pending and not detail then
                pending = item
                if not pcall(stream.write, stream, "body " .. item.id .. "\n") then
                    pending, f.hits[item] = nil, false
                end
            end
        end
        if hit then table.insert(result, item) end
    end
    return result
end

-- Пустой запрос снимает фильтр. Слабые ключи не удерживают устаревшие снимки.
local function search(term)
    if not valid() or term == nil then return end
    term = vim.trim(term)
    filters[current] = term ~= "" and {
        text = term, needle = vim.fn.tolower(term), hits = setmetatable({}, { __mode = "k" })
    } or nil
    detail = nil
    render(true)
end

-- Для узких окон оставляем короткие названия вкладок.
local short = { network = "Net", redux = "Redux", zustand = "Zus", components = "Comp" }

-- Обрезаем строку по видимым колонкам с учётом широких символов.
local function clipped(text, width)
    if width <= 0 then return "" end
    text = vim.fn.strcharpart(text, 0, width + 1):gsub("%c", " ")
    if vim.fn.strdisplaywidth(text) <= width then return text end
    local n = width - 1
    while n > 0 and vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, n)) >= width do n = n - 1 end
    return vim.fn.strcharpart(text, 0, n) .. "…"
end

-- В зависимости от ширины помещаем в winbar вкладки, статус связи, фильтр и подсказки.
local function header(width, count)
    local left = width
    -- Учитываем реальную ширину и экранируем проценты в пользовательском запросе.
    local function span(group, text)
        left = left - vim.fn.strdisplaywidth(text)
        return "%#Hermes" .. group .. "#" .. text:gsub("%%", "%%%%") .. "%*"
    end

    -- Сохраняем положение вкладок при изменении фильтра, выбора и счётчиков.
    local tabs = width >= 108 and span("Brand", " Hermes  ") or ""
    local names = width >= 76 and titles or short
    for _, k in ipairs(kinds) do
        if width >= 48 or k == current then
            local active = k == current
            local label = width >= 48 and names[k] or clipped(titles[k], math.max(1, width - 20))
            local tab = " " .. label
            if width < 98 then tab = tab .. " " end
            tabs = tabs .. span(active and "Selected" or "Tab", tab)
            if width >= 98 then
                local number = (k == "components" and " %4d " or " %3d "):format(#data[k])
                tabs = tabs .. span(active and "SelectedCount" or "Count", number)
            end
            tabs = tabs .. span("Hints", " ")
        end
    end

    local state = stream and "LIVE" or "OFFLINE"
    local status = span(stream and "Live" or "Offline", width >= 60 and "  ● " .. state .. " " or " ● ")
    if lost then
        status = span("Dropped", left >= 48 and "  dropped events" or "  !") .. status
    end
    local filter = ""
    if filters[current] then
        local hits = ("%d/%d"):format(count, #data[current])
        if pending and current == "network" then hits = hits .. "…" end
        local reset = left >= 48 and (span("HintKey", "   Esc") .. span("Hints", " Reset")) or ""
        local total = left >= 16 and span("CountText", "  " .. hits) or ""
        local label = span("Filter", left >= 22 and "  Filter  " or " / ")
        local query = clipped(filters[current].text, math.min(32, left))
        filter = label .. span("Query", query) .. total .. reset
    end

    local actions, full, compact = {}, 0, 0
    -- Сразу считаем ширину полной подсказки и варианта с одними клавишами.
    local function add(key, label, alias)
        alias = alias or key
        actions[#actions + 1] = { key, label, alias }
        full = full + 3 + #key + 1 + #label
        compact = compact + 2 + #alias
    end
    add("Tab", "Switch")
    if detail then
        add("Backspace", "Back", "BS")
        if current == "components" then add("e", "Edit") else add("[ ]", "Browse") end
        if current == "network" then add("b", "Reload body") end
    else
        add("Enter", current == "components" and "Inspect" or "Details")
    end
    if current == "components" then add("r", "Refresh") end
    add("f", "Filter")
    if current ~= "components" then add("c", "Clear") end
    add("q", "Close")

    -- Клавиши выделяем жирным курсивом. По мере сужения окна убираем пояснения.
    local hints = ""
    if full <= left then
        for _, item in ipairs(actions) do
            hints = hints .. span("HintKey", "   " .. item[1]) .. span("Hints", " " .. item[2])
        end
    elseif compact <= left then
        for _, item in ipairs(actions) do hints = hints .. span("HintKey", "  " .. item[3]) end
    elseif left >= 8 then
        hints = span("HintKey", "  Tab  f")
    end
    return tabs .. hints .. "%=" .. filter .. status
end

-- События фоновых вкладок меняют только счётчики. Крупное дерево React при этом не трогаем.
local count, redraw = 0, false
local function refresh(header_only)
    if not valid() then return end
    redraw = redraw or not header_only
    if timer then return end
    -- За 100 мс объединяем все запросы обновления. Полная перерисовка имеет приоритет.
    timer = vim.defer_fn(function()
        local full = redraw
        timer, redraw = nil, false
        if not valid() then return end
        if full then
            render()
        else
            vim.wo[win].winbar = header(api.nvim_win_get_width(win), count)
        end
    end, 100)
end

-- Сохраняем позицию в списке по ID. Карточка раскрывается минимум на 58 % высоты редактора.
render = function(reset)
    if not valid() then return end
    local pos = api.nvim_win_get_cursor(win)
    local selected = type(reset) == 'table' and reset or (not reset and not detail and pos[1] > 1 and visible[pos[1]])
    local rows, index = filtered(), 1
    local f = filters[current]
    count = #rows
    vim.wo[win].winbar = header(api.nvim_win_get_width(win), count)
    local lines, headings = {}, {}
    visible = {}
    if detail then
        lines, headings = describe(detail)
        if not list_height then
            list_height = api.nvim_win_get_height(win)
            api.nvim_win_resize(win, -1, math.max(list_height, math.floor(vim.o.lines * 0.58)))
        end
        if not reset then index = pos[1] end
    else
        body = nil
        if list_height then
            api.nvim_win_resize(win, -1, list_height)
            list_height = nil
        end
        -- В журналах новые события показываем сверху. У дерева React сохраняем порядок узлов.
        for i = 1, #rows do
            local item = rows[current == "components" and i or #rows - i + 1]
            lines[i], visible[i] = row(item), item
            if selected and selected.id == item.id then index = i end
        end
        if #rows == 0 then
            local cap = current == "network" and "network" or "state"
            if f then
                lines = { pending and current == "network" and "Filtering response bodies…" or
                    "No matching entries. Press f to filter or Esc to reset." }
            elseif not stream then
                lines = { "Attach with :HermesAttach [port] or F5 to begin." }
            elseif current == "components" then
                lines = { react_status or "No mounted components. Press r to refresh." }
            elseif capabilities[cap] == false then
                lines = { "This runtime does not support " .. (cap == "network" and "Network.enable" or "Runtime.addBinding") .. "." }
            elseif current == "network" then
                lines = { "Waiting for HTTP requests from " .. target, "Only requests made after attach appear here." }
            else
                local helper = current == "redux" and "hermesRedux" or "hermesZustand"
                lines = { "Waiting for " .. titles[current] .. " events from " .. target,
                    "Use :HermesHelper " .. current .. " to open the dev helper and setup notes.",
                    "Connect " .. helper .. ".ts in your app, then dispatch an action or change the store." }
            end
        end
    end
    vim.wo[win].wrap = detail ~= nil
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)

    -- Метки используют индексы байтов. Нумерацию строк преобразуем в отсчёт от нуля.
    local function color(line, from, to, group)
        api.nvim_buf_set_extmark(buf, ns, line - 1, from, { end_col = to, hl_group = group })
    end
    if detail then
        color(1, 0, #lines[1], "Title")
        for i in pairs(headings) do color(i, 0, #lines[i], "Function") end
        if current == "network" or current == "components" then color(2, 0, #lines[2], "Special") end
        if current == "components" then
            for i, field in pairs(field_lines) do
                if field.slot then color(i, 2, 5, "DiagnosticOk") end
            end
        end
        -- Для длинных ответов ограничиваем подсветку JSON первыми 1000 строками.
        for i = 3, math.min(1000, #lines) do
            local first, last = lines[i]:find('"[^"]+":')
            if first then color(i, first-1, last-1, "Identifier") end
        end
    else
        for i, item in ipairs(visible) do
            if current ~= "components" then color(i, 0, 12, "Comment") end
            if current == "components" then
                local start = math.min(item.depth,28)*2 + 4
                color(i, start, start + #item.name, "Function")
                color(i, start + #item.name, #lines[i], "Comment")
            elseif current == "network" then
                local code = tonumber(item.status) or 0
                local group = (item.error or code >= 400) and "DiagnosticError" or
                    (code >= 300 and "DiagnosticWarn" or (code > 0 and "DiagnosticOk" or "Comment"))
                color(i, 15, 15 + #item.method, "Function")
                local start = 17 + math.max(7, #item.method)
                color(i, start, start + #status(item), group)
            else
                color(i, 15, #lines[i], current == "redux" and "Function" or "Type")
            end
        end
    end
    api.nvim_win_set_cursor(win, { math.min(index,#lines), reset and 0 or pos[2] })
end

-- Изменение размера влияет только на содержимое winbar.
api.nvim_create_autocmd("WinResized", {
    group = api.nvim_create_augroup("HermesInspectorResize", { clear = true }),
    callback = function()
        if valid() and vim.tbl_contains(vim.v.event.windows, win) then refresh(true) end
    end,
})

-- Очищаем раздел или всю историю. Для дерева React запрашиваем актуальный снимок.
local function clear(kind)
    if kind == "components" then return end
    if stream and (not kind or kind == "network") then pcall(stream.write, stream, "clear\n") end
    if kind then
        data[kind], filters[kind] = {}, nil
    else
        data, filters, lost = empty(), {}, false
    end
    if not kind or kind == "network" then network_index, pending, body = {}, nil, nil end
    if not kind or kind == current then visible = {} end
    detail = nil
    if current == "components" then react("tree") end
    render(true)
end

-- Все разделы используют одно нижнее окно высотой 14 строк.
local function show(kind)
    current, detail = kind, nil
    if kind == "components" then react("tree") end
    if not valid() then
        list_height, body = nil, nil
        vim.cmd("botright 14new")
        win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
        api.nvim_buf_set_name(buf, "Hermes Inspector " .. buf)
        -- Служебный буфер не сохраняется и освобождается при закрытии окна.
        vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].buflisted = "nofile", "wipe", false
        vim.bo[buf].swapfile, vim.bo[buf].modeline, vim.bo[buf].undolevels = false, false, -1
        -- Фиксируем буфер и высоту панели, скрываем номера строк и колонку знаков.
        vim.wo[win].number, vim.wo[win].relativenumber = false, false
        vim.wo[win].winfixbuf = true
        vim.wo[win].signcolumn, vim.wo[win].winfixheight = "no", true

        -- Русская раскладка повторяет физические клавиши английской.
        local ru = { e = "у", r = "к", q = "й", b = "и", c = "с", f = "ф", ["["] = "х", ["]"] = "ъ" }
        -- Все сочетания действуют только в панели и выполняются без ожидания продолжения.
        local function map(key, fn)
            local opts = { buffer = buf, silent = true, nowait = true }
            vim.keymap.set("n", key, fn, opts)
            if ru[key] then vim.keymap.set("n", ru[key], fn, opts) end
        end
        -- Правка и принудительное обновление компонента или всего дерева.
        map("e", edit_field)
        map("r", function()
            if current == "components" then
                react(detail and "inspect" or "tree", detail)
                render()
            end
        end)
        -- Поиск действует в текущем разделе до нажатия Esc.
        map("f", function()
            vim.ui.input({ prompt = "Filter " .. titles[current] .. "  " }, search)
        end)
        map("<Esc>", function() if filters[current] then search("") end end)
        -- В последнем окне оставляем новый пустой буфер, чтобы не закрыть Neovim.
        map("q", function()
            detail, body = nil, nil
            if vim.fn.winnr("$") == 1 then
                vim.wo[win].winfixbuf = false
                vim.wo[win].winbar = ""
                vim.cmd.enew()
            else
                api.nvim_win_close(win, true)
            end
        end)
        -- Очистка текущей истории и переход по кругу к следующему разделу.
        map("c", function() clear(current) end)
        map("<Tab>", function()
            show(kinds[(vim.fn.index(kinds, current) + 1) % #kinds + 1])
        end)

        -- Возвращаем курсор к исходной записи даже после поступления новых событий.
        local function back()
            local previous = detail
            detail = nil
            render(previous or true)
        end

        -- Загружаем детали только по запросу. Снимок React редактируем отдельно от дерева.
        local function open(item)
            if not item then return end
            detail = item
            if current == "components" then
                detail = vim.deepcopy(item)
                detail.fields, detail.revision = nil, nil
                react("inspect", detail)
            else
                read_body()
            end
            render(true)
        end
        -- Enter переключает список и детали, Backspace возвращает к списку.
        map("<CR>", function()
            if detail then return back() end
            open(visible[api.nvim_win_get_cursor(win)[1]])
        end)
        map("<BS>", back)
        -- Повторное чтение тела HTTP-ответа в обход кэша.
        map("b", function() read_body(true); render() end)

        -- Листаем карточки в порядке отфильтрованных строк.
        local function move(delta)
            if not detail then return end
            local rows = filtered()
            -- Порядок хранения событий обратен порядку строк в окне.
            if current ~= "components" then delta = -delta end
            for i, item in ipairs(rows) do
                if detail.id == item.id then return open(rows[i + delta]) end
            end
        end
        -- Квадратные скобки открывают предыдущую или следующую запись.
        map("[", function() move(-1) end)
        map("]", function() move(1) end)
    else
        api.nvim_set_current_win(win)
    end
    render(true)
end

-- Принимаем события только от активного моста. Старый процесс может завершиться позже.
function M.receive(proc, item)
    if proc ~= stream then return end
    local k = item.kind
    if k == "react" then
        if item.event == "tree" then
            data.components = item.rows
            -- За один проход помечаем строки дерева и проверяем наличие открытого компонента.
            local selected = current == "components" and detail
            local mounted = false
            for _, node in ipairs(item.rows) do
                node.kind = "components"
                if selected and node.id == selected.id then mounted = true end
            end
            if selected then
                if not mounted then
                    detail.fields, detail.revision = nil, nil
                    react_status = "Component unmounted. Press Backspace to return."
                end
            else
                react_status = item.clipped and "Showing the first 5000 components" or nil
            end
        elseif item.event == "fields" then
            if current ~= "components" or not detail or detail.id ~= item.id then return end
            local first = not detail.fields
            detail.fields, detail.revision = item.fields, item.revision
            react_status = item.message ~= "" and item.message or nil
            render()
            if first and valid() then
                for i = 1, api.nvim_buf_line_count(buf) do
                    if field_lines[i] and field_lines[i].slot then
                        api.nvim_win_set_cursor(win, { i, 0 })
                        break
                    end
                end
            end
            return
        elseif item.event == "reset" then
            data.components = {}
            if current == "components" then detail = nil end
            react_status = "React runtime changed. Press r to reconnect."
        else
            react_status = item.message
            if current == "components" then vim.notify(react_status, vim.log.levels.WARN) end
        end
        refresh(current ~= "components")
        return
    end
    if k == "capability" then
        -- Открываем панель один раз за сеанс, сохраняя фокус исходного окна.
        -- После q новые запросы и остановки отладчика не должны её возвращать.
        local first = next(capabilities) == nil
        capabilities[item.name] = item.ok
        if first and not valid() then
            local source = api.nvim_get_current_win()
            local ok, err = pcall(show, "network")
            if api.nvim_win_is_valid(source) then api.nvim_set_current_win(source) end
            if ok then
                auto_win = win
            else
                vim.notify("Hermes Inspector: " .. tostring(err), vim.log.levels.WARN)
            end
        end
    elseif k == "overflow" then
        lost = true
    elseif k == "body" then
        -- Один ответ может одновременно понадобиться поиску и открытой карточке.
        local f = filters.network
        if pending and pending.id == item.id then
            if f then f.hits[pending] = matches(f, pending, item) end
            pending = nil
        end
        local request = data.network[network_index[item.id]]
        if request and item.cacheable then request.preview = item end
        if valid() and detail and current == "network" and item.id == detail.id then body = item end
    elseif data[k] then
        local rows = data[k]
        -- Индекс по ID позволяет обновить запрос без перебора неограниченной истории.
        local index = k == "network" and network_index[item.id]
        if index then
            local old = rows[index]
            item.preview = old.preview
            rows[index] = item
            if detail == old then
                detail = item
                if valid() and item.finished and not old.finished then read_body() end
            end
        else
            if k == "network" then
                if item.finished or item.status then return end
                network_index[item.id] = #rows + 1
            end
            rows[#rows + 1] = item
        end
    end
    -- Не переписываем буфер при событиях в другом разделе или для чужой карточки.
    local background = data[k] and (k ~= current or (detail and detail.id ~= item.id))
    refresh(background or (k == "body" and current ~= "network") or k == "overflow")
end

-- При смене подключения сбрасываем все фильтры, снимки и возможности прежнего приложения.
function M.start(proc, label)
    stream, target, capabilities = proc, label, {}
    filters, pending, react_status, field_lines = {}, nil, nil, {}
    data, network_index, visible, lost, detail, body = empty(), {}, {}, false, nil, nil
    if valid() and current == "components" then react("tree") end
    render(true)
end

-- Отсоединяем живые данные React, оставляем журналы и ранее загруженные ответы в памяти.
function M.stop(proc)
    if stream == proc then
        stream, pending, react_status, field_lines = nil, nil, nil, {}
        data.components = {}
        if current == "components" then detail = nil end
        -- Автоматически закрываем только то окно, которое открыли сами при подключении.
        if auto_win == win and valid() and #api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(win)) > 1 then
            pcall(api.nvim_win_close, win, true)
        end
        auto_win = nil
        if body and body.text == "Loading…" then body.text = "Disconnected." end
        refresh()
    end
end

-- Команда поиска может быть вызвана и за пределами окна инспектора.
function M.search(term)
    if not valid() or api.nvim_get_current_win() ~= win then show(current or "network") end
    search(term)
end

-- Публичные обработчики команд, объявленных в hermes.lua.
M.show, M.clear = show, clear
return M
