vim.lsp.config("*", {
    capabilities = require("mini.completion").get_lsp_capabilities(),
})

-- Keep SourceKit away from C-family buffers.
vim.lsp.config("sourcekit", { filetypes = { "swift" } })

vim.lsp.enable({
    "sourcekit",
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
