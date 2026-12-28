-- Внешние линтеры читают текущий текст через stdin. Дополнительные правила
-- для Jason, N3 и OBO добавляются позже в agent_ontology.lua.
local lint = require("lint")
lint.linters_by_ft = {
    python = { "ruff" },
    html = { "htmlhint" },
    markdown = { "markdownlint-cli2" },
    dockerfile = { "hadolint" },
}

-- Запускать проверки только при определении типа и после сохранения файла.
-- При записи из другого окна nvim_buf_call даёт линтеру правильный буфер.
vim.api.nvim_create_autocmd({ "FileType", "BufWritePost" }, {
    group = vim.api.nvim_create_augroup("FileLinters", { clear = true }),
    desc = "Lint files on open and save",
    callback = function(event)
        local buf = event.buf
        local options = vim.bo[buf]
        if options.buftype ~= "" or not lint.linters_by_ft[options.filetype] then return end
        -- Искать локальные правила проекта относительно самого файла.
        local function check()
            local name = vim.api.nvim_buf_get_name(buf)
            lint.try_lint(nil, { cwd = name ~= "" and vim.fs.dirname(name) or nil })
        end
        if buf == vim.api.nvim_get_current_buf() then check() else vim.api.nvim_buf_call(buf, check) end
    end,
})

-- Использовать Biome для диагностики рядом с основным языковым сервером.
vim.lsp.config("biome", {
    filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact", "json", "jsonc", "css" },
    -- Не разрешать серверу динамически включить второе форматирование.
    capabilities = { textDocument = {
        formatting = { dynamicRegistration = false },
        rangeFormatting = { dynamicRegistration = false },
        onTypeFormatting = { dynamicRegistration = false },
    } },
    -- Предпочитать каталог с конфигом Biome. Для отдельного файла взять его папку.
    root_dir = function(buf, on_dir)
        local root = vim.fs.root(buf, { "biome.json", "biome.jsonc", ".biome.json", ".biome.jsonc", "package.json", ".git" })
        on_dir(root or vim.fs.dirname(vim.api.nvim_buf_get_name(buf)))
    end,
    -- Оставить команды форматирования основному серверу и при статической регистрации.
    on_init = function(client)
        client.server_capabilities.documentFormattingProvider = false
        client.server_capabilities.documentRangeFormattingProvider = false
        client.server_capabilities.documentOnTypeFormattingProvider = nil
    end,
})

-- Для Go и Rust получать результаты Staticcheck и Clippy через уже работающий LSP.
vim.lsp.config("gopls", { settings = { gopls = { staticcheck = true } } })
vim.lsp.config("rust_analyzer", {
    settings = { ["rust-analyzer"] = { check = { command = "clippy" } } },
})
