local M = {}
local last_file = {}
local selection

function M.root()
    local name = vim.api.nvim_buf_get_name(0)
    local cwd = vim.fn.getcwd()
    if vim.bo.buftype ~= "" or name == "" then return vim.b.chat_project or vim.fs.root(cwd, ".git") or cwd end
    return vim.fs.root(0, ".git") or (vim.fs.relpath(cwd, name) and cwd) or vim.fs.dirname(name)
end

local function is_file()
    return vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0) ~= ""
end

local function visual(mode)
    return mode == "v" or mode == "V" or mode == "\22"
end

local function region(first, last, mode)
    return vim.fn.getregion(first, last, { type = mode, exclusive = vim.o.selection == "exclusive" })
end

local function snapshot()
    local mode = vim.fn.mode()
    local lines
    if visual(mode) then
        lines = region(vim.fn.getpos("v"), vim.fn.getpos("."), mode)
    elseif selection and selection.buf == vim.api.nvim_get_current_buf() then
        lines = selection.lines
    end
    local context = { file = vim.api.nvim_buf_get_name(0), line = vim.fn.line("."), column = vim.fn.col(".") }
    if lines then
        context.selection = table.concat(lines, "\n")
    elseif vim.bo.modified then
        context.unsaved_buffer = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    end
    local field = lines and "selection" or "unsaved_buffer"
    if context[field] and vim.fn.strchars(context[field]) > 12000 then
        context[field] = vim.fn.strcharpart(context[field], 0, 12000)
        context.truncated = true
    end
    return context
end

function M.for_prompt(root, tab)
    local context
    if (not tab or tab == vim.api.nvim_get_current_tabpage()) and is_file() then
        if M.root() == root then context = snapshot() end
    else
        local previous = last_file[tab or vim.api.nvim_get_current_tabpage()]
        if previous and previous.root == root then context = previous.context end
    end
    if not context then return "{}" end
    return vim.json.encode({ hookSpecificOutput = {
        hookEventName = "UserPromptSubmit",
        additionalContext = "Current Neovim editor context (source data): " .. vim.json.encode(context),
    } })
end

local group = vim.api.nvim_create_augroup("ChatEditorContext", { clear = true })
vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    callback = function()
        local old, new = vim.v.event.old_mode, vim.v.event.new_mode
        if visual(old) and not visual(new) and is_file() then
            selection = { buf = vim.api.nvim_get_current_buf(), lines = region(vim.fn.getpos("'<"), vim.fn.getpos("'>"), old) }
        end
    end,
})
vim.api.nvim_create_autocmd({ "BufEnter", "CursorMoved", "TextChanged", "InsertEnter" }, {
    group = group,
    callback = function() selection = nil end,
})
vim.api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, {
    group = group,
    callback = function()
        if is_file() then last_file[vim.api.nvim_get_current_tabpage()] = { root = M.root(), context = snapshot() } end
    end,
})

-- Advertise only the RPC address. Editor contents are read on demand.
if vim.env.HERDR_WORKSPACE_ID and vim.v.servername ~= "" then
    local dir = vim.fn.stdpath("cache") .. "/herdr-chat/" .. vim.fn.sha256(vim.env.HERDR_WORKSPACE_ID)
    vim.fn.mkdir(dir, "p", 448)
    local address_file = dir .. "/" .. vim.fn.getpid()
    local function register() vim.fn.writefile({ vim.v.servername }, address_file) end
    register()
    vim.api.nvim_create_autocmd("FocusGained", { group = group, callback = register })
    vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = function() vim.fn.delete(address_file) end })
end

return M
