-- При первой установке PackChanged срабатывает до появления плагина в runtimepath.
-- Подключить его Lua-модули для сборки сервера Jason, не запуская plugin/ дважды.
vim.api.nvim_create_autocmd("PackChanged", {
    group = vim.api.nvim_create_augroup("JasonServerBuild", { clear = true }),
    desc = "Build the Jason language server after installation or update",
    callback = function(event)
        local change = event.data
        if change.spec.name ~= "jason.nvim" or change.kind == "delete" then return end
        if not change.active then vim.cmd.packadd({ "jason.nvim", bang = true }) end
        require("jason.server").build({ wait = true })
    end,
})

-- Общий список зависимостей. Версии фиксирует nvim-pack-lock.json, обновляет :PackUpdate.
vim.pack.add({
    -- Интерфейс, поиск, сниппеты и дополнение кода.
    "https://github.com/nvim-mini/mini.nvim",
    "https://github.com/ibhagwan/fzf-lua",
    "https://github.com/rafamadriz/friendly-snippets",
    "https://github.com/github/copilot.vim",

    -- Конфигурации серверов, внешние проверки и адаптеры отладки.
    "https://github.com/neovim/nvim-lspconfig",
    "https://github.com/mfussenegger/nvim-lint",
    "https://github.com/mfussenegger/nvim-dap",
    "https://github.com/jbyuki/one-small-step-for-vimkind",

    -- На один сеанс выбирается один Java-клиент. По умолчанию используется IntelliJ.
    vim.env.NVIM_JAVA_LSP == "jdtls" and "https://github.com/mfussenegger/nvim-jdtls"
        or "https://github.com/JetBrains/intellij-lsp.nvim",

    -- AgentSpeak, онтологии и синтаксические деревья.
    "https://github.com/RayIci/jason.nvim",
    "https://github.com/vim-scripts/n3.vim",
    { src = "https://github.com/nvim-treesitter/nvim-treesitter", version = "main" },
})

-- Запомнить каталог запуска до первой смены проекта и подготовить команду поиска.
require("global_files")

-- Всплывающие уведомления показывают только текст, без времени и служебных полей.
require("mini.notify").setup({
    content = {
        format = function(notif) return notif.msg end,
    },
})

-- Включить подсказки командной строки и операции с парными символами.
require("mini.cmdline").setup()
require("mini.surround").setup()

-- Перенести операции с изменениями Git под <Leader>g, сохранив штатные gh и gH.
local diff = require("mini.diff")
diff.setup({
    mappings = { apply = "<Leader>ga", reset = "<Leader>gr", textobject = "<Leader>ga" },
})

-- В Normal применить операцию ко всему изменению под курсором. В Visual
-- оставляем mini.diff обработку только выделенных строк.
local function current_hunk(action)
    -- Сначала проверить, что для буфера доступно сравнение с Git.
    return function()
        if not vim.b.minidiff_summary then
            vim.notify("No Git diff available for this buffer", vim.log.levels.INFO)
            return ""
        end
        return diff.operator(action) .. "<Cmd>lua MiniDiff.textobject()<CR>"
    end
end
vim.keymap.set("n", "<leader>ga", current_hunk("apply"), { expr = true, desc = "Stage hunk under cursor" })
vim.keymap.set("n", "<leader>gr", current_hunk("reset"), { expr = true, desc = "Reset hunk under cursor" })

-- Пусть an/in и g] продолжают работать штатно. Следующий текстовый объект — aN/iN.
require("mini.ai").setup({
    mappings = { around_next = "aN", inside_next = "iN", goto_right = "" },
})

-- Показывать доступные продолжения Space и g через 300 мс в Normal и Visual.
local clue = require("mini.clue")
clue.setup({
    triggers = {
        { mode = { "n", "x" }, keys = "<Leader>" },
        { mode = { "n", "x" }, keys = "g" },
    },
    clues = {
        clue.gen_clues.g(),
        { mode = { "n", "x" }, keys = "<Leader>a", desc = "+AI chat" },
        { mode = { "n", "x" }, keys = "<Leader>f", desc = "+Find" },
        { mode = { "n", "x" }, keys = "<Leader>g", desc = "+Git" },
        { mode = { "n", "x" }, keys = "<Leader>l", desc = "+LSP" },
        { mode = "n", keys = "<Leader>o", desc = "+Ontology" },
    },
    window = { delay = 300 },
})

-- Подбирать сниппеты по языку файла. Tab и Shift-Tab обрабатывает completion.lua.
local snippets = require("mini.snippets")
snippets.setup({
    snippets = { snippets.gen_loader.from_lang() },
    mappings = { jump_next = "", jump_prev = "" },
})

-- Общий фильтр mini.completion сам сортирует варианты от локального LSP сниппетов.
local snippet_client = snippets.start_lsp_server({ match = false })
require("completion").setup(snippet_client)

-- После смены темы убрать цветные метки полей обоих движков сниппетов.
vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("SnippetHighlights", { clear = true }),
    desc = "Clear snippet field highlights",
    callback = function()
        for _, name in ipairs({
            "SnippetTabstop", "SnippetTabstopActive",
            "MiniSnippetsCurrent", "MiniSnippetsCurrentReplace", "MiniSnippetsFinal",
            "MiniSnippetsUnvisited", "MiniSnippetsVisited",
        }) do
            vim.api.nvim_set_hl(0, name, {})
        end
    end,
})
