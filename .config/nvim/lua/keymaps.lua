-- Пробел служит общим префиксом. Задать его до регистрации сочетаний mini.nvim.
vim.g.mapleader = " "

-- Показывать и скрывать терминал текущей вкладки, сохраняя запущенный процесс.
vim.keymap.set("n", "<leader>t", function()
    require("terminal_panel").toggle()
end, { desc = "Toggle terminal panel" })

-- Открыть Codex для текущего проекта с контекстом файла или выделения.
vim.keymap.set({ "n", "x" }, "<leader>ac", function()
    require("terminal_panel").toggle_chat("codex")
end, { desc = "Toggle Codex chat" })

-- У Claude Code своя панель и отдельный сеанс для каждого проекта.
vim.keymap.set({ "n", "x" }, "<leader>aa", function()
    require("terminal_panel").toggle_chat("claude")
end, { desc = "Toggle Claude Code chat" })

-- Открыть lazygit в отдельной вкладке для репозитория файла или рабочего каталога.
vim.keymap.set("n", "<leader>gg", function()
    local root = vim.fs.root(0, ".git") or vim.fs.root(vim.fn.getcwd(), ".git")
    if not root then
        vim.notify("Open a Git repository to use lazygit", vim.log.levels.INFO)
        return
    end
    vim.cmd.tabnew()
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].bufhidden = "wipe"
    vim.fn.jobstart({ "lazygit" }, {
        term = true,
        cwd = root,
        -- Закрыть только исходное окно после успеха. При ошибке оставить вывод видимым.
        on_exit = vim.schedule_wrap(function(_, code)
            if code ~= 0 or not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then return end
            if vim.fn.tabpagenr("$") == 1 and vim.fn.winnr("$") == 1 then
                vim.api.nvim_win_call(win, vim.cmd.enew)
            else
                vim.api.nvim_win_close(win, false)
            end
        end),
    })
    vim.cmd.startinsert()
end, { desc = "Open lazygit for current repository" })

-- Показать изменения Git прямо в тексте, если для буфера есть база сравнения.
vim.keymap.set("n", "<leader>gd", function()
    local diff = require("mini.diff")
    if not diff.get_buf_data() then
        vim.notify("No Git diff available for this buffer", vim.log.levels.INFO)
        return
    end
    diff.toggle_overlay()
end, { desc = "Toggle inline Git diff" })

-- Выход из Insert через jk и сброс подсветки последнего поиска через Ctrl-C.
vim.keymap.set("i", "jk", "<Esc>", { desc = "Exit Insert mode" })
vim.keymap.set("n", "<C-c>", ":nohl<CR>", { desc = "Clear search highlighting", silent = true })

-- Переходить между окнами по Ctrl и клавишам движения без дополнительного Ctrl-W.
for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
    vim.keymap.set("n", "<C-" .. key .. ">", "<C-w>" .. key, { desc = "Focus window " .. direction })
end

-- Показать серверы, которые действительно подключены к текущему буферу.
vim.keymap.set("n", "<leader>li", function()
    local names = {}
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = 0 })) do names[#names + 1] = client.name end
    table.sort(names)
    local message = #names > 0 and ("LSP: " .. table.concat(names, ", ")) or "No LSP clients attached to this buffer"
    vim.notify(message, vim.log.levels.INFO)
end, { desc = "Show LSP clients for current buffer" })

-- Собрать ошибки и предупреждения всех буферов в одном списке.
vim.keymap.set("n", "<leader>ld", "<cmd>FzfLua diagnostics_workspace severity_limit=WARN<CR>", { desc = "Find errors and warnings across buffers" })

-- Перенести штатную комбинацию gra в группу <Leader>l, не оставляя конфликтов.
for _, mode in ipairs({ "n", "x" }) do
    if vim.fn.maparg("gra", mode) ~= "" then vim.keymap.del(mode, "gra") end
end
-- Запрашивать выбор действия даже при единственном варианте, в том числе для диапазона.
vim.keymap.set({ "n", "x" }, "<leader>la", function()
    require("fzf-lua").lsp_code_actions({ jump1 = false, silent = true })
end, { desc = "Choose and apply a code action" })

-- Без поддержки перехода к определению оставить штатную команду gd.
vim.keymap.set("n", "gd", function()
    local clients = vim.lsp.get_clients({ bufnr = 0, method = "textDocument/definition" })
    return #clients > 0 and "<cmd>FzfLua lsp_definitions jump1=true<CR>" or "gd"
end, { expr = true, desc = "Go to LSP definition or local declaration" })

-- Поиск ссылок, реализаций и типов. Для единственной реализации или типа перейти сразу.
vim.keymap.set("n", "grr", "<cmd>FzfLua lsp_references<CR>", { desc = "Find references to symbol under cursor" })
vim.keymap.set("n", "gri", "<cmd>FzfLua lsp_implementations jump1=true<CR>", { desc = "Go to implementation" })
vim.keymap.set("n", "grt", "<cmd>FzfLua lsp_typedefs jump1=true<CR>", { desc = "Go to type definition" })

-- Искать символы во всём проекте, показывая текущий документ первым.
vim.keymap.set("n", "gs", function()
    require("project_symbols").open()
end, { desc = "Find project symbols, current file first" })

-- Передвигать блоки и менять отступы без потери выделения.
vim.keymap.set("v", "J", ":m '>+1<CR>gv=gv", { desc = "Move selected lines down and reindent" })
vim.keymap.set("v", "K", ":m '<-2<CR>gv=gv", { desc = "Move selected lines up and reindent" })
vim.keymap.set("v", "<", "<gv", { desc = "Unindent and keep selection" })
vim.keymap.set("v", ">", ">gv", { desc = "Indent and keep selection" })

-- Объединять строки с возвратом курсора. При прокрутке и поиске центрировать текст.
vim.keymap.set("n", "J", "mzJ`z", { desc = "Join lines and keep cursor position" })
vim.keymap.set("n", "<C-d>", "<C-d>zz", { desc = "Scroll down half a page and center cursor" })
vim.keymap.set("n", "<C-u>", "<C-u>zz", { desc = "Scroll up half a page and center cursor" })
vim.keymap.set("n", "n", "nzzzv", { desc = "Center next search match and open folds" })
vim.keymap.set("n", "N", "Nzzzv", { desc = "Center previous search match and open folds" })

-- Вставлять поверх выделения без потери регистра. y/Y копируют в системный буфер, d удаляет без копирования.
vim.keymap.set("x", "<leader>p", [["_dP]], { desc = "Paste over selection and preserve register" })
vim.keymap.set({ "n", "v" }, "<leader>y", [["+y]], { desc = "Yank to system clipboard" })
vim.keymap.set("n", "<leader>Y", [["+Y]], { desc = "Yank to end of line to system clipboard" })
vim.keymap.set({ "n", "v" }, "<leader>d", "\"_d", { desc = "Delete into black hole register" })

-- Подставить слово под курсором в шаблон замены по файлу и дать отредактировать замену.
vim.keymap.set("n", "<leader>s", [[:%s/\<<C-r><C-w>\>/<C-r><C-w>/gI<Left><Left><Left>]], { desc = "Replace word under cursor" })

-- Искать файлы, текст проекта, записи quickfix и открытые буферы.
vim.keymap.set("n", "<leader>ff", "<cmd>FzfLua global<CR>", { desc = "Open global picker" })
vim.keymap.set("n", "<leader>fs", "<cmd>FzfLua project_live_grep<CR>", { desc = "Live grep in project" })
vim.keymap.set("n", "<leader>fq", "<cmd>FzfLua quickfix<CR>", { desc = "Search quickfix list" })
vim.keymap.set("n", "<leader>fb", "<cmd>FzfLua buffers<CR>", { desc = "Find buffer" })

-- В Normal искать слово целиком, не захватывая совпадения внутри других слов.
vim.keymap.set("n", "<leader>fw", function()
    local fzf = require("fzf-lua")
    fzf.live_grep({
        search = vim.fn.expand("<cword>"),
        rg_opts = "--word-regexp " .. fzf.config.globals.grep.rg_opts,
    })
end, { desc = "Live grep word under cursor" })

-- В Visual искать выделенный фрагмент, включая переводы строк.
vim.keymap.set("x", "<leader>fw", function()
    local fzf = require("fzf-lua")
    local lines = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = vim.fn.mode() })
    fzf.live_grep({
        search = table.concat(lines, "\n"),
        rg_glob = false,
        rg_opts = #lines > 1 and "--multiline " .. fzf.config.globals.grep.rg_opts or nil,
    })
end, { desc = "Live grep selected text" })

-- Открывать локальные сообщения окна, справку или список сочетаний.
vim.keymap.set("n", "<leader>fl", "<cmd>FzfLua loclist<CR>", { desc = "Search window location list" })
vim.keymap.set("n", "<leader>fh", "<cmd>FzfLua helptags<CR>", { desc = "Search help tags" })
vim.keymap.set("n", "<leader>fk", "<cmd>FzfLua keymaps<CR>", { desc = "Search keymaps" })

-- Загружать встроенный просмотр дерева отмен только при первом обращении.
vim.keymap.set("n", "<leader>u", function()
    if vim.fn.exists(":Undotree") == 0 then
        vim.cmd.packadd("nvim.undotree")
    end
    vim.cmd.Undotree()
end, { desc = "Toggle undo tree" })

-- Добавить право на исполнение только существующему файлу. Путь передаётся без shell.
vim.keymap.set("n", "<leader>X", function()
    local path = vim.api.nvim_buf_get_name(0)
    if vim.bo.buftype ~= "" or vim.fn.filereadable(path) ~= 1 then
        vim.notify("Open a saved file first", vim.log.levels.WARN)
        return
    end
    -- Пока выполняется chmod, можно продолжать редактирование.
    vim.system({ "chmod", "+x", path }, { text = true }, vim.schedule_wrap(function(result)
        if result.code ~= 0 then vim.notify(vim.trim(result.stderr), vim.log.levels.ERROR) end
    end))
end, { desc = "Make current file executable" })
