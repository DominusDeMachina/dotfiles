vim.pack.add({
    { src = "https://github.com/nvim-treesitter/nvim-treesitter", version = "main" },
})

local treesitter = require("nvim-treesitter")
local group = vim.api.nvim_create_augroup("ConfiguredTreesitter", { clear = true })

-- vim.pack defers plugin scripts until after init.lua. Register Jason before install().
require("jason.treesitter").register()
vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "TSUpdate",
    callback = function()
        require("nvim-treesitter.parsers").jacamo = {
            install_info = {
                path = vim.fn.stdpath("config") .. "/tree-sitter-jacamo",
                queries = "queries",
                generate = true,
                generate_from_json = false,
            },
        }
    end,
})

local parsers = {
    "typescript", "tsx", "javascript", "json", "python", "bash", "rust",
    "html", "css", "dockerfile", "go", "swift", "kotlin",
    "sparql", "turtle", "xml", "java", "sql", "jason", "jacamo",
}

-- Keep each JDBC call in its own SQL tree, even across nested Java concatenations.
vim.treesitter.query.add_directive("jdbc-fragments!", function(match, _, _, directive)
    local id = directive[2]
    local fragments = {}
    local function collect(node)
        local kind = node:type()
        if kind == "string_fragment" or kind == "multiline_string_fragment" then
            fragments[#fragments + 1] = node
        elseif kind == "string_literal" or kind == "parenthesized_expression" or kind == "binary_expression" then
            for child in node:iter_children() do
                if child:named() then collect(child) end
            end
        end
    end
    collect(match[id][1])
    match[id] = fragments
end, { force = true })

vim.treesitter.language.register("turtle", "ntriples")
vim.treesitter.language.register("xml", { "owl", "owlxml", "rdfxml" })
local installation = treesitter.install(parsers)

vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = {
        "typescript", "typescriptreact", "javascript", "javascriptreact", "json", "python",
        "sh", "bash", "rust", "html", "css", "dockerfile", "go",
        "swift", "kotlin", "java", "xml", "sparql", "turtle", "ntriples", "owl", "owlxml", "rdfxml", "jason", "jacamo",
    },
    desc = "Enable Tree-sitter highlighting",
    callback = function(event)
        local buf, ft = event.buf, event.match
        installation:await(vim.schedule_wrap(function()
            if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == ft then
                if ft == "jason" and vim.treesitter.highlighter.active[buf] then return end
                local lang = vim.treesitter.language.get_lang(ft)
                if lang and vim.treesitter.language.add(lang) then
                    vim.treesitter.start(buf, lang)
                end
            end
        end))
    end,
})

vim.api.nvim_create_autocmd("PackChanged", {
    group = group,
    desc = "Update parsers when nvim-treesitter is updated",
    callback = function(event)
        if event.data.spec.name == "nvim-treesitter" and event.data.kind == "update" then
            vim.cmd.TSUpdate()
        end
    end,
})
