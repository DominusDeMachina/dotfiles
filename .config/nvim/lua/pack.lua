vim.pack.add({ 
    'https://github.com/nvim-mini/mini.nvim',
    { src = "https://github.com/ibhagwan/fzf-lua" },
    { src = "https://github.com/rafamadriz/friendly-snippets" },
    { src = "https://github.com/neovim/nvim-lspconfig" },
})

require("mini.notify").setup({
    content = {
        format = function(notif)
            return notif.msg
        end,
    },
})

require("mini.cmdline").setup({})

require("mini.surround").setup({})

local diff = require("mini.diff")
diff.setup({
    -- Preserve Neovim's gh and gH Select-mode commands.
    mappings = { apply = "<Leader>ga", reset = "<Leader>gr", textobject = "<Leader>ga" },
})

-- Supply the hunk motion in Normal mode. Visual mode uses the selected lines.
local function current_hunk(action)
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

require("mini.ai").setup({
    -- Keep Neovim's an/in incremental selection and g] tag lookup.
    mappings = { around_next = "aN", inside_next = "iN", goto_right = "" },
})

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

local snippets = require("mini.snippets")
snippets.setup({
    snippets = { snippets.gen_loader.from_lang() },
    -- completion.lua dispatches Tab to Copilot or the active snippet.
    mappings = { jump_next = "", jump_prev = "" },
})
local snippet_client = snippets.start_lsp_server({ match = false })
require("completion").setup(snippet_client)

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

require("global_files")()


