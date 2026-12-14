vim.pack.add({ "https://github.com/mfussenegger/nvim-lint" })

local lint = require("lint")
lint.linters_by_ft = {
    python = { "ruff" },
    html = { "htmlhint" },
    markdown = { "markdownlint-cli2" },
    dockerfile = { "hadolint" },
}

vim.api.nvim_create_autocmd({ "FileType", "BufWritePost" }, {
    group = vim.api.nvim_create_augroup("FileLinters", { clear = true }),
    desc = "Lint files on open and save",
    callback = function(event)
        if vim.bo[event.buf].buftype ~= "" or not lint.linters_by_ft[vim.bo[event.buf].filetype] then
            return
        end
        vim.api.nvim_buf_call(event.buf, function()
            lint.try_lint(nil, { cwd = vim.fs.dirname(vim.api.nvim_buf_get_name(event.buf)) })
        end)
    end,
})

vim.lsp.config("biome", {
    filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact", "json", "jsonc", "css" },
    capabilities = { textDocument = {
        formatting = { dynamicRegistration = false },
        rangeFormatting = { dynamicRegistration = false },
        onTypeFormatting = { dynamicRegistration = false },
    } },
    root_dir = function(buf, on_dir)
        local root = vim.fs.root(buf, { "biome.json", "biome.jsonc", ".biome.json", ".biome.jsonc", "package.json", ".git" })
        on_dir(root or vim.fs.dirname(vim.api.nvim_buf_get_name(buf)))
    end,
    on_init = function(client)
        -- Use Biome for linting alongside the existing language servers.
        client.server_capabilities.documentFormattingProvider = false
        client.server_capabilities.documentRangeFormattingProvider = false
        client.server_capabilities.documentOnTypeFormattingProvider = nil
    end,
})
vim.lsp.enable("biome")

vim.lsp.config("gopls", { settings = { gopls = { staticcheck = true } } })
vim.lsp.config("rust_analyzer", {
    settings = { ["rust-analyzer"] = { check = { command = "clippy" } } },
})
