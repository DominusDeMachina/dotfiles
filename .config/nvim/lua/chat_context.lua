-- Снимки хранятся в памяти отдельно для каждой вкладки и выдаются только её проекту.
local M, api = {}, vim.api
local last_file = {}
local selection
local limit = 12000 -- Число символов контекста, включая переводы строк.

-- Для чата используем его проект, для файла ищем Git или ближайший подходящий каталог.
function M.root()
    local name = api.nvim_buf_get_name(0)
    local cwd = vim.fn.getcwd()
    if vim.bo.buftype ~= "" or name == "" then return vim.b.chat_project or vim.fs.root(cwd, ".git") or cwd end
    return vim.fs.root(0, ".git") or (vim.fs.relpath(cwd, name) and cwd) or vim.fs.dirname(name)
end

-- Пропускаем терминалы, служебные окна и безымянные буферы.
local function is_file()
    return vim.bo.buftype == "" and api.nvim_buf_get_name(0) ~= ""
end

-- Visual бывает посимвольным, построчным и блочным (Ctrl-V).
local function visual(mode)
    return mode == "v" or mode == "V" or mode == "\22"
end

-- Ограничиваем по символам, чтобы не разрезать UTF-8. Для короткого текста подсчёт не нужен.
local function limited(text)
    if #text <= limit then return text end
    local prefix = vim.fn.strcharpart(text, 0, limit)
    return prefix, #prefix < #text or nil
end

-- Читаем только начало диапазона строк [first, stop), даже если это большой файл в одну строку.
-- В UTF-8 четырёх байтов на символ достаточно. Ещё один символ позволяет заметить усечение.
local function buffer_text(first, stop)
    local cutoff = api.nvim_buf_get_offset(0, first) + 4 * (limit + 1)
    if api.nvim_buf_get_offset(0, stop) <= cutoff then
        return limited(table.concat(api.nvim_buf_get_lines(0, first, stop, false), "\n"))
    end

    -- Находим строку с границей по байтам без копирования промежуточных строк в Lua.
    local low, high = first, stop
    while low + 1 < high do
        local mid = math.floor((low + high) / 2)
        if api.nvim_buf_get_offset(0, mid) <= cutoff then low = mid else high = mid end
    end
    local col = cutoff - api.nvim_buf_get_offset(0, low)
    return limited(table.concat(api.nvim_buf_get_text(0, first, 0, low, col, {}), "\n"))
end

-- В построчном режиме можно читать префикс напрямую. Остальные формы выделения вычисляет Neovim.
local function region(first, last, mode)
    if mode == "V" then
        return buffer_text(math.min(first[2], last[2]) - 1, math.max(first[2], last[2]))
    end
    local lines = vim.fn.getregion(first, last, { type = mode, exclusive = vim.o.selection == "exclusive" })
    return limited(table.concat(lines, "\n"))
end

-- Приоритет у выделения. Текст всего файла нужен лишь при наличии несохранённых правок.
local function snapshot()
    local context = { file = api.nvim_buf_get_name(0), line = vim.fn.line("."), column = vim.fn.col(".") }
    local mode = vim.fn.mode()
    if visual(mode) then
        context.selection, context.truncated = region(vim.fn.getpos("v"), vim.fn.getpos("."), mode)
    elseif selection and selection.buf == api.nvim_get_current_buf() then
        context.selection, context.truncated = selection.text, selection.truncated
    elseif vim.bo.modified then
        context.unsaved_buffer, context.truncated = buffer_text(0, api.nvim_buf_line_count(0))
    end
    return context
end

-- Точка входа RPC для UserPromptSubmit. Не передаём контекст другой вкладки или проекта.
function M.for_prompt(root, tab)
    local context
    local current = api.nvim_get_current_tabpage()
    if (not tab or tab == current) and is_file() then
        if M.root() == root then context = snapshot() end
    else
        local previous = last_file[tab or current]
        if previous and previous.root == root then context = previous.context end
    end
    if not context then return "{}" end
    return vim.json.encode({ hookSpecificOutput = {
        hookEventName = "UserPromptSubmit",
        additionalContext = "Current Neovim editor context (source data): " .. vim.json.encode(context),
    } })
end

-- Подписываемся на частые события движения только пока нужно помнить выделение.
local group = api.nvim_create_augroup("ChatEditorContext", { clear = true })
local expiry = api.nvim_create_augroup("ChatSelectionExpiry", { clear = true })
local function forget_selection()
    selection = nil
    api.nvim_clear_autocmds({ group = expiry })
end

-- После выхода из Visual сохраняем уже ограниченный фрагмент до первого движения или правки.
api.nvim_create_autocmd("ModeChanged", {
    group = group,
    pattern = "[vV\22]:*",
    callback = function(event)
        local old, new = event.match:match("^([^:]+):(.*)$")
        if visual(old) and not visual(new) and is_file() then
            -- После удаления фрагмента старые метки иногда уже выходят за границы строки.
            local ok, text, truncated = pcall(region, vim.fn.getpos("'<"), vim.fn.getpos("'>"), old)
            if not ok then return forget_selection() end
            if not selection then
                api.nvim_create_autocmd({ "BufEnter", "CursorMoved", "TextChanged", "InsertEnter" }, {
                    group = expiry,
                    callback = forget_selection,
                })
            end
            selection = { buf = api.nvim_get_current_buf(), text = text, truncated = truncated }
        end
    end,
})

-- При переходе в чат или другое окно сохраняем координаты и текст последнего файла вкладки.
api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, {
    group = group,
    callback = function()
        if is_file() then last_file[api.nvim_get_current_tabpage()] = { root = M.root(), context = snapshot() } end
    end,
})

-- Освобождаем снимки закрытых вкладок. Номер вкладки и её постоянный идентификатор различаются.
api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
        for tab in pairs(last_file) do
            if not api.nvim_tabpage_is_valid(tab) then last_file[tab] = nil end
        end
    end,
})

-- В Herdr публикуем лишь путь к RPC-сокету в закрытом каталоге рабочего пространства.
if vim.env.HERDR_WORKSPACE_ID and vim.v.servername ~= "" then
    local dir = vim.fn.stdpath("cache") .. "/herdr-chat/" .. vim.fn.sha256(vim.env.HERDR_WORKSPACE_ID)
    vim.fs.mkdir(dir, { parents = true, mode = 448 }) -- 0700, доступ только владельцу.
    local address_file = dir .. "/" .. vim.fn.getpid()

    -- Время записи подсказывает внешнему обработчику, какой редактор был активен последним.
    local function register() vim.fn.writefile({ vim.v.servername }, address_file) end
    register()
    api.nvim_create_autocmd("FocusGained", { group = group, callback = register })

    -- При штатном выходе удаляем адрес только этого процесса.
    api.nvim_create_autocmd("VimLeavePre", { group = group, callback = function() vim.fn.delete(address_file) end })
end

return M
