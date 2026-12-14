local M = {}
local api = vim.api
local cache = vim.fn.stdpath("cache") .. "/protege"
local origin_pid

local function remember(buf)
    if #api.nvim_list_uis() == 0 or vim.v.servername == "" or vim.bo[buf].buftype ~= "" then return end
    local path = vim.uv.fs_realpath(api.nvim_buf_get_name(buf))
    if not path then return end
    vim.fn.mkdir(cache, "p", 448)
    local target = cache .. "/" .. vim.fn.sha256(path)
    local tmp = target .. "." .. vim.fn.getpid()
    vim.fn.writefile({ vim.v.servername }, tmp)
    assert(vim.uv.fs_rename(tmp, target))
end

-- Ghostty can have several app instances. Identify the one hosting this TUI.
local function ghostty_pid()
    local pid = vim.fn.getpid()
    while pid and pid > 1 do
        local proc = vim.system({ "/bin/ps", "-o", "ppid=,comm=", "-p", tostring(pid) }, { text = true }):wait()
        local parent, exe = (proc.stdout or ""):match("^%s*(%d+)%s+(.-)%s*$")
        if exe and exe:match("/Ghostty%.app/Contents/MacOS/ghostty$") then return pid end
        pid = tonumber(parent)
    end
end

-- Called over local Neovim RPC. Keep existing edits, tabs and cursor position.
function M.reveal(path)
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf) and vim.uv.fs_realpath(api.nvim_buf_get_name(buf)) == path then
            local win = vim.fn.win_findbuf(buf)[1]
            if win then
                api.nvim_set_current_win(win)
            else
                vim.cmd.sbuffer({ args = { tostring(buf) } })
            end
            if not vim.bo[buf].modified then vim.cmd.checktime({ args = { tostring(buf) } }) end
            vim.cmd.redraw()
            if vim.env.HERDR_TAB_ID and vim.fn.executable("herdr") == 1 then
                vim.system({ "herdr", "tab", "focus", vim.env.HERDR_TAB_ID }):wait(1500)
            end
            local pid = origin_pid or ghostty_pid()
            if pid then
                local activate = 'ObjC.import("AppKit"); function run(a) { return '
                    .. '$.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(a[0])).activateWithOptions(3) }'
                vim.system({ "/usr/bin/osascript", "-l", "JavaScript", "-e", activate, tostring(pid) })
            else
                vim.system({ "/usr/bin/open", "-b", "com.mitchellh.ghostty" })
            end
            return true
        end
    end
    return false
end

function M.setup()
    local group = api.nvim_create_augroup("ProtegeOntology", { clear = true })
    api.nvim_create_autocmd({ "BufWinEnter", "BufWritePost" }, {
        group = group, pattern = { "*.owl", "*.omn", "*.owx", "*.ofn", "*.rdf", "*.ttl", "*.obo", "*.nt", "*.jsonld", "*.n3" },
        callback = function(event) remember(event.buf) end,
    })
    api.nvim_create_user_command("ProtegeOpen", function()
        local buf = api.nvim_get_current_buf()
        local path = api.nvim_buf_get_name(buf)
        if vim.bo[buf].buftype ~= "" or path == "" then
            vim.notify("Open a named ontology file first", vim.log.levels.WARN)
            return
        end
        local saved = vim.fn.filereadable(path) == 1
        if not saved or vim.bo[buf].modified then
            local buttons = saved and "&Save and open\nOpen last saved &version\n&Cancel" or "&Save and open\n&Cancel"
            local choice = vim.fn.confirm("Open this ontology in Protégé?", buttons, saved and 3 or 2)
            if choice == 1 then
                vim.cmd.write()
            elseif not saved or choice ~= 2 then
                return
            end
        end
        remember(buf)
        if #api.nvim_list_uis() > 0 then
            local front = vim.system({ "/usr/bin/osascript", "-l", "JavaScript", "-e",
                'ObjC.import("AppKit"); $.NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier',
            }, { text = true }):wait()
            origin_pid = tonumber(front.stdout)
        end
        local bundle = "edu.stanford.protege"
        local running = vim.system({ "/usr/bin/lsappinfo", "find", "bundleid=" .. bundle }, { text = true }):wait()
        local command = { "/usr/bin/open", "-b", bundle }
        -- On cold start Protégé can receive macOS file events before its OWL editor exists.
        if not (running.stdout or ""):find("ASN:", 1, true) then table.insert(command, "--args") end
        table.insert(command, path)
        local result = vim.system(command, { text = true }):wait()
        if result.code ~= 0 then vim.notify(vim.trim(result.stderr), vim.log.levels.ERROR) end
    end, { desc = "Open current ontology in Protégé" })
    vim.keymap.set("n", "<leader>op", "<cmd>ProtegeOpen<CR>", { desc = "Open ontology in Protégé" })
end

return M
