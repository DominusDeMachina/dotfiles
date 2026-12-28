-- Сообщить всем серверам, какие виды дополнений умеет обрабатывать mini.completion.
vim.lsp.config("*", {
    capabilities = require("mini.completion").get_lsp_capabilities(),
})

-- Ограничить SourceKit файлами Swift, чтобы он не запускался для C и C++.
vim.lsp.config("sourcekit", { filetypes = { "swift" } })

-- Встроенный клиент Neovim выбирает сервер по типу файла и корню проекта.
-- Параметры Go, Rust и Biome задаются в linters.lua до активации серверов.
vim.lsp.enable({
    "sourcekit",
    "tsc", -- Нативный сервер TypeScript для TS, TSX, JS и JSX.
    "jsonls",
    "pyright",
    "bashls",
    "rust_analyzer",
    "html",
    "cssls",
    "markdown_oxide",
    "dockerls",
    "gopls",
    "lua_ls",
    "biome",
})
