vim.lsp.config("*", {
    capabilities = require("mini.completion").get_lsp_capabilities(),
})

vim.lsp.enable({
    "tsc", -- TypeScript, TSX, JavaScript and JSX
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
})
