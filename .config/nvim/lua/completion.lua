local M = {}
local api = vim.api
local ontology = require("ontology_completion")
local completion = require("mini.completion")
local snippets = require("mini.snippets")

-- При отсутствии предложения Copilot сначала проверить поля mini.snippets,
-- затем встроенного сниппета. В обычном тексте вернуть исходную клавишу.
local function snippet_or_tab(direction, key)
    local session = snippets.session.get()
    if session and session.buf_id == api.nvim_get_current_buf() then
        snippets.session.jump(direction == 1 and "next" or "prev")
        return ""
    end
    if vim.snippet.active({ direction = direction }) then
        return vim.keycode(("<Cmd>lua vim.snippet.jump(%d)<CR>"):format(direction))
    end
    return vim.keycode(key)
end

-- Задать параметры до запуска plugin/copilot.vim и обрабатывать клавиши централизованно.
local function setup_copilot()
    vim.g.copilot_no_maps = true
    vim.g.copilot_command = "copilot-language-server"
    vim.g.copilot_lsp_settings = { telemetry = { telemetryLevel = "off" } }
    -- Разрешить одновременную подсказку и меню. Начинать запрос после паузы в наборе.
    vim.g.copilot_hide_during_completion = false
    vim.g.copilot_idle_delay = 180
    vim.api.nvim_create_user_command("LspCopilotSignIn", "Copilot setup", {})
    vim.api.nvim_create_user_command("LspCopilotSignOut", "Copilot signout", {})

    -- Отменять устаревший запрос вместе с его текстом. На CursorMovedI сам плагин
    -- уже вызывает Schedule после этого обработчика, поэтому второй таймер не нужен.
    api.nvim_create_autocmd({ "CursorMovedI", "TextChangedP" }, {
        group = api.nvim_create_augroup("CopilotPreview", { clear = true }),
        desc = "Discard stale Copilot previews when the input changes",
        callback = function(event)
            vim.fn["copilot#Dismiss"]()
            if event.event == "TextChangedP" then vim.fn["copilot#Schedule"]() end
        end,
    })

    -- Tab принимает текст Copilot. Открытое меню нужно закрыть до вставки,
    -- подтвердив выбранный пункт или отменив меню, если выбора ещё нет.
    vim.keymap.set("i", "<Tab>", function()
        local keys = vim.fn["copilot#Accept"]("")
        if keys == "" then return snippet_or_tab(1, "<Tab>") end
        completion.stop({ "completion" })
        if vim.fn.pumvisible() == 1 then
            local selected = vim.fn.complete_info({ "selected" }).selected
            return vim.keycode(selected == -1 and "<C-e>" or "<C-y>") .. keys
        end
        return keys
    end, { expr = true, replace_keycodes = false, silent = true, desc = "Accept Copilot suggestion or Tab" })

    -- Shift-Tab листает варианты Copilot или возвращается к предыдущему полю.
    vim.keymap.set("i", "<S-Tab>", function()
        if vim.fn["copilot#GetDisplayedSuggestion"]().text == "" then
            return snippet_or_tab(-1, "<S-Tab>")
        end
        return vim.fn["copilot#Next"]()
    end, { expr = true, replace_keycodes = false, silent = true, desc = "Next Copilot suggestion or Shift-Tab" })
end

-- Хранить совпадения только для текущего префикса, по 256 строк на блок.
-- При вводе следующей буквы заново читается лишь изменённая часть текста.
local block_size = 256
local buffers = {}

-- Обновлять индекс и при правках из Lua, отмене, перезагрузке или выгрузке буфера.
local function watch(buf)
    local cache = { blocks = {} }
    local attached = api.nvim_buf_attach(buf, false, {
        -- Строки нумеруются с нуля, конец диапазона не включён. Если число строк
        -- изменилось, все блоки ниже тоже смещаются.
        on_lines = function(_, _, _, first, last, new_last)
            local start = math.floor(first / block_size)
            if last ~= new_last then
                for index in pairs(cache.blocks) do
                    if index >= start then cache.blocks[index] = nil end
                end
            else
                for index = start, math.floor((last - 1) / block_size) do cache.blocks[index] = nil end
            end
        end,
        -- После :edit! номера старых блоков больше не связаны с содержимым файла.
        on_reload = function() cache.blocks = {} end,
        -- Освободить ссылки на слова закрытого буфера.
        on_detach = function() buffers[buf] = nil end,
    })
    if attached then buffers[buf] = cache end
    return cache
end

-- Найти уникальные слова в исходном порядке по правилам 'iskeyword' самого Neovim.
local function scan(buf, pattern, first, last)
    local words, found = {}, {}
    for _, match in ipairs(vim.fn.matchbufline(buf, pattern, first, last)) do
        local word = match.text
        if not found[word] then
            found[word] = true
            words[#words + 1] = word
        end
    end
    return words
end

-- Уточнять найденные варианты при удлинении запроса. Для нового слова или
-- других правил разделения слов построить индекс заново, без старых совпадений.
local function append_buffer_words(items, base, seen)
    if base == "" or vim.fn.match(base, [[^\k\+$]]) < 0 then return end
    local prefix = vim.regex([[\c^\V]] .. vim.fn.escape(base, [[\]]))
    local current_keywords = vim.bo.iskeyword
    for _, buf in ipairs(api.nvim_list_bufs()) do
        local opts = vim.bo[buf]
        if api.nvim_buf_is_loaded(buf) and opts.buflisted and opts.buftype == "" then
            local cache = buffers[buf] or watch(buf)
            if not cache.base or not vim.startswith(base, cache.base)
                or cache.keywords ~= opts.iskeyword or cache.current ~= current_keywords then
                cache.base, cache.keywords, cache.current = base, opts.iskeyword, current_keywords
                cache.pattern = [[\c\<\V]] .. vim.fn.escape(base, [[\]]) .. [[\m\k*]]
                cache.blocks = {}
            end
            local count = api.nvim_buf_line_count(buf)
            for start = 0, count - 1, block_size do
                local index = start / block_size
                local words = cache.blocks[index]
                if not words then
                    words = scan(buf, cache.pattern, start + 1, math.min(start + block_size, count))
                    cache.blocks[index] = words
                end
                for _, word in ipairs(words) do
                    if word ~= base and not seen[word] and (base == cache.base or prefix:match_str(word)) then
                        seen[word] = true
                        items[#items + 1] = {
                            label = word,
                            kind = vim.lsp.protocol.CompletionItemKind.Text,
                            labelDetails = { description = "Buffer" },
                        }
                    end
                end
            end
        end
    end
end

-- Настроить единое меню дополнения. Идентификатор клиента отличает сниппеты
-- от обычных ответов LSP, даже когда у вариантов одинаковый текст.
function M.setup(snippet_client)
    setup_copilot()
    ontology.setup()
    completion.setup({
        lsp_completion = {
            -- Сначала LSP, затем термины онтологии, слова буферов и в конце сниппеты.
            process_items = function(items, base)
                local result, templates, seen = {}, {}, {}
                for _, item in ipairs(completion.default_process_items(items, base)) do
                    if item.client_id == snippet_client then
                        templates[#templates + 1] = item
                    else
                        seen[item.filterText or vim.trim(item.label)] = true
                        result[#result + 1] = item
                    end
                end
                ontology.append(result, base, seen)
                append_buffer_words(result, base, seen)
                return vim.list_extend(result, templates)
            end,
        },
    })
end

return M
