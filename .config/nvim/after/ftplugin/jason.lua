local api = vim.api
local buf = api.nvim_get_current_buf()
local parser = vim.treesitter.get_parser(buf, "jason")
if not parser then return end

-- Only flag source[...] as an annotation. source(bob)[source(alice)] is valid.
local query = vim.treesitter.query.parse("jason", [[
    (_ annotations: (list
        (literal !arguments !namespace !negation
            functor: (atom) @name
            annotations: (list)) @source)
        (#eq? @name "source"))
]])
local ns = api.nvim_create_namespace("JasonSourceAnnotation")
local function check_source()
    local tree = parser:parse()[1]
    local warnings = {}
    for id, node in query:iter_captures(tree:root(), buf) do
        if query.captures[id] == "source" then
            local row, col, end_row, end_col = node:range()
            warnings[#warnings + 1] = {
                lnum = row, col = col, end_lnum = end_row, end_col = end_col,
                severity = vim.diagnostic.severity.WARN,
                source = "Jason",
                message = "source[...] adds an annotation. Did you mean source(...)?",
            }
        end
    end
    vim.diagnostic.set(ns, buf, warnings)
end

local autocmd = api.nvim_create_autocmd({ "TextChanged", "InsertLeave", "BufWritePost" }, {
    buffer = buf, callback = check_source, desc = "Check Jason source annotations",
})
vim.b.undo_ftplugin = (vim.b.undo_ftplugin or "")
    .. (" | lua vim.api.nvim_del_autocmd(%d); vim.diagnostic.reset(%d, 0)"):format(autocmd, ns)
check_source()
