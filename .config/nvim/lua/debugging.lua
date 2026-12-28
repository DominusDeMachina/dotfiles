vim.pack.add({
    "https://github.com/mfussenegger/nvim-dap",
    "https://github.com/jbyuki/one-small-step-for-vimkind",
})

local dap = require("dap")
local widgets = require("dap.ui.widgets")
local data = vim.fn.stdpath("data") .. "/debug-adapters/"
local function project_dir()
    return vim.fs.root(0, { "package.json", "pyproject.toml", "go.mod", "Cargo.toml", ".git" })
        or vim.fs.dirname(vim.api.nvim_buf_get_name(0))
end

dap.adapters.python = { type = "executable", command = vim.fn.expand("~/.local/bin/debugpy-adapter") }
dap.configurations.python = { {
    name = "Python: current file", type = "python", request = "launch",
    program = "${file}", cwd = project_dir, console = "integratedTerminal",
    pythonPath = function()
        for _, dir in ipairs({ vim.env.VIRTUAL_ENV or "", project_dir() .. "/.venv", project_dir() .. "/venv" }) do
            if dir ~= "" and vim.fn.executable(dir .. "/bin/python") == 1 then return dir .. "/bin/python" end
        end
        return vim.fn.exepath("python3")
    end,
} }

dap.adapters.go = {
    type = "server", host = "127.0.0.1", port = "${port}",
    executable = { command = "dlv", args = { "dap", "--listen=127.0.0.1:${port}" } },
}
dap.configurations.go = {
    { type = "go", request = "launch", name = "Go: package", mode = "debug", program = "${fileDirname}", cwd = project_dir },
    { type = "go", request = "launch", name = "Go: package tests", mode = "test", program = "${fileDirname}", cwd = project_dir },
}

-- Build with debug symbols. Cargo reports the executable for the actual host, profile and target directory.
local function rust_program()
    local manifest = vim.fs.find("Cargo.toml", { path = vim.fs.dirname(vim.api.nvim_buf_get_name(0)), upward = true })[1]
    local output = vim.fn.tempname()
    local cmd = manifest and { "cargo", "build", "--bins", "--message-format=json-render-diagnostics", "--manifest-path", manifest }
        or { "rustc", "-g", vim.api.nvim_buf_get_name(0), "-o", output }
    local cwd = manifest and vim.fs.dirname(manifest) or project_dir()
    return coroutine.create(function(co)
        vim.system(cmd, { cwd = cwd, text = true }, vim.schedule_wrap(function(result)
            if result.code ~= 0 then
                vim.notify(result.stderr, vim.log.levels.ERROR)
                coroutine.resume(co, dap.ABORT)
                return
            end
            if not manifest then coroutine.resume(co, output); return end
            local bins = {}
            for line in result.stdout:gmatch("[^\n]+") do
                local ok, artifact = pcall(vim.json.decode, line)
                if ok and artifact.reason == "compiler-artifact" and type(artifact.executable) == "string" then
                    table.insert(bins, artifact.executable)
                end
            end
            if #bins == 1 then coroutine.resume(co, bins[1]); return end
            if #bins == 0 then vim.notify("No Cargo binary target found"); coroutine.resume(co, dap.ABORT); return end
            vim.ui.select(bins, { prompt = "Rust executable" }, function(bin) coroutine.resume(co, bin or dap.ABORT) end)
        end))
    end)
end
dap.adapters.lldb = { type = "executable", command = "/usr/bin/xcrun", args = { "lldb-dap" } }
dap.configurations.swift = { {
    type = "lldb", request = "launch", name = "Swift: debug a macOS executable",
    cwd = function() return vim.fs.root(0, "Package.swift") or project_dir() end,
    program = function()
        local root = vim.fs.root(0, "Package.swift")
        local dir = root and (root .. "/.build/debug/") or (project_dir() .. "/")
        local path = vim.fn.input("Swift executable: ", dir, "file")
        if path == "" or path == dir then return dap.ABORT end
        if vim.fn.executable(path) == 1 and vim.fn.isdirectory(path) == 0 then return path end
        vim.notify("Select a built macOS executable", vim.log.levels.WARN)
        return dap.ABORT
    end,
} }
dap.configurations.rust = { { type = "lldb", request = "launch", name = "Rust: build and debug",
    program = rust_program, cwd = project_dir } }

for _, kind in ipairs({ "pwa-node", "pwa-chrome" }) do
    dap.adapters[kind] = {
        type = "server", host = "127.0.0.1", port = "${port}",
        executable = { command = "node", args = { data .. "js-debug/src/dapDebugServer.js", "${port}", "127.0.0.1" } },
    }
end

local hermes = { type = "hermes", request = "attach", name = "React Native: attach to Hermes" }
dap.adapters.hermes = require("hermes").adapter

dap.listeners.after.event_initialized.hermes = function(session)
    if session.adapter.hermes and session.parent and not session.hermes_connected then
        session.hermes_connected = true
        vim.notify("Hermes attached · " .. session.adapter.hermes)
    end
end

-- DebugScopes otherwise runs all global getters, even after a step invalidates
-- their references. Leave the Hermes getter previews expandable on demand.
dap.listeners.before.variables.hermes = function(session, err, response)
    if not session.adapter.hermes or err or not response then return end
    for _, variable in ipairs(response.variables or {}) do
        local hint = variable.presentationHint
        if type(hint) == "table" then hint.lazy = nil end
    end
end

-- Share the native widgets across adapters. Scopes arrives after the jump to
-- the source, so opening the panels here keeps the cursor in the editor.
local api = vim.api
local panels
local function visible(view)
    return view and view.win and api.nvim_win_is_valid(view.win) and api.nvim_win_get_buf(view.win) == view.buf
end

local function close_panels(session)
    if not panels or panels.session ~= session then return end
    local old = panels
    panels = nil
    if old.frames then pcall(old.frames.close) end
    if old.scopes then pcall(old.scopes.close) end
    -- Hide the REPL without deleting its output or command history.
    -- The singleton can get a different window ID after :DapToggleRepl.
    if old.repl then pcall(dap.repl.close, { mode = "toggle" }) end
end

local function open_panels(session)
    if session.closed or session ~= dap.session() or not session.stopped_thread_id or not session.current_frame then return end
    if panels and panels.session ~= session then close_panels(panels.session) end
    if not panels then
        panels = { session = session }
        session.on_close.auto_panels = vim.schedule_wrap(close_panels)
    end
    local title = session.adapter.hermes and "Hermes" or session.config.type or "Debug"
    local function label(win, name)
        vim.wo[win].winbar = " " .. title:gsub("%%", "%%%%") .. "  /  " .. name
    end
    local function sidebar(key, name, command)
        if visible(panels[key]) then return end
        local view = widgets.sidebar(widgets[key], { wrap = false }, command)
        panels[key] = view
        local buf, win = view.open()
        -- "wipe" makes the standard Frames widget close when choosing a frame.
        vim.bo[buf].bufhidden = key == "frames" and "delete" or "wipe"
        vim.wo[win].winfixbuf = true
        label(win, name)
    end
    local wide = vim.o.columns >= 100
    local width = math.min(80, math.floor(vim.o.columns / 3))
    local height = math.min(12, math.max(3, math.floor(vim.o.lines / 5)))
    if not visible(panels.repl) then
        local buf, win = dap.repl.open({}, ("botright %dsplit"):format(height))
        panels.repl = { buf = buf, win = win }
        label(win, "REPL")
    end
    sidebar("scopes", "Scopes", wide and ("botright %dvsplit"):format(width) or ("botright %dsplit"):format(height))
    if not visible(panels.frames) then
        api.nvim_win_call(panels.scopes.win, function()
            sidebar("frames", "Frames", wide and "belowright split" or "rightbelow vsplit")
        end)
    end
end

dap.listeners.after.scopes.auto_panels = function(session, _, _, request)
    if request and session.current_frame and session.current_frame.id == request.frameId then
        vim.schedule(function() open_panels(session) end)
    end
end

-- Some adapters acknowledge "continue" without a continued event. A quick
-- step can send both a continued and a stopped event; keep the same windows.
local function on_resume(session)
    if not panels or panels.session ~= session then return end
    vim.defer_fn(function()
        if not session.stopped_thread_id then close_panels(session) end
    end, 200)
end
for _, event in ipairs({ "event_continued", "continue", "next", "stepIn", "stepOut" }) do
    dap.listeners.after[event].auto_panels = on_resume
end
dap.listeners.after.event_exited.auto_panels = close_panels
dap.listeners.after.event_terminated.auto_panels = close_panels

-- Hermes reports a breakpoint as a pause on its single JS thread. nvim-dap
-- would otherwise skip the jump to the source line and the request for scopes.
dap.listeners.before.event_stopped.hermes = function(session, event)
    if session.adapter.hermes and event.reason == "pause" and event.threadId ~= nil then
        event.allThreadsStopped = true
    end
end

local browser = {
    type = "pwa-chrome", request = "launch", name = "Chrome: development server", webRoot = project_dir,
    url = function() return vim.fn.input("URL: ", "http://localhost:5173") end,
}
for _, ft in ipairs({ "javascript", "javascriptreact", "typescript", "typescriptreact" }) do
    local node = {
        type = "pwa-node", request = "launch", name = "Node: current file",
        program = "${file}", cwd = project_dir, sourceMaps = true, console = "internalConsole",
    }
    if ft ~= "javascript" then node.runtimeArgs = { "--import", data .. "tsx/node_modules/tsx/dist/loader.mjs" } end
    dap.configurations[ft] = { node, browser, hermes }
end
dap.configurations.html = { {
    type = "pwa-chrome", request = "launch", name = "Chrome: current HTML file",
    file = "${file}", webRoot = "${fileDirname}",
}, browser }
dap.configurations.css = { browser }

local bash = data .. "bash/extension/"
dap.adapters.bashdb = { type = "executable", command = "node", args = { bash .. "out/bashDebug.js" } }
dap.configurations.sh = { {
    type = "bashdb", request = "launch", name = "Bash: current script", program = "${file}", cwd = "${fileDirname}",
    pathBash = "/opt/homebrew/bin/bash", pathBashdb = bash .. "bashdb_dir/bashdb",
    pathBashdbLib = bash .. "bashdb_dir", pathCat = "/bin/cat", pathMkfifo = "/usr/bin/mkfifo",
    pathPkill = "/usr/bin/pkill", terminalKind = "debugConsole", env = vim.empty_dict(), args = {},
} }
dap.configurations.bash = dap.configurations.sh

local lua_dir = data .. "lua/extension"
dap.adapters["lua-local"] = { type = "executable", command = "node", args = { lua_dir .. "/extension/debugAdapter.js" } }
dap.adapters.nlua = { type = "server", host = "127.0.0.1", port = 8086 }
dap.configurations.lua = {
    { type = "lua-local", request = "launch", name = "LuaJIT: current file", extensionPath = lua_dir,
        program = { lua = vim.fn.exepath("luajit"), file = "${file}" }, cwd = "${fileDirname}" },
    { type = "nlua", request = "attach", name = "Neovim Lua: attach to :DebugLuaServer" },
}
vim.api.nvim_create_user_command("DebugLuaServer", function() require("osv").launch({ host = "127.0.0.1", port = 8086 }) end,
    { desc = "Allow the other Neovim instance to debug this one" })

local function map(key, action, desc) vim.keymap.set("n", key, action, { desc = desc }) end
map("<F5>", dap.continue, "Start or continue debugging")
map("<F9>", dap.toggle_breakpoint, "Toggle breakpoint")
map("<F10>", dap.step_over, "Step over")
map("<F11>", dap.step_into, "Step into")
map("<S-F11>", dap.step_out, "Step out")
map("<S-F5>", function()
    local session = dap.session()
    if session and session.adapter.hermes then return dap.disconnect({ terminateDebuggee = false }) end
    dap.terminate()
end, "Stop debugging")
-- Herdr can deliver Shift-F5 and Shift-F11 as the higher function keys.
if vim.env.HERDR_ENV == "1" then
    vim.keymap.set("n", "<F17>", "<S-F5>", { remap = true, desc = "Stop debugging (Herdr)" })
    vim.keymap.set("n", "<F23>", "<S-F11>", { remap = true, desc = "Step out (Herdr)" })
end
map("<F8>", function() widgets.hover() end, "Inspect value under cursor")
for name, widget in pairs({ DebugScopes = widgets.scopes, DebugFrames = widgets.frames }) do
    vim.api.nvim_create_user_command(name, function() widgets.centered_float(widget) end, {})
end

vim.api.nvim_create_user_command("Hermes", function(opts)
    require("hermes").devtools(opts.args)
end, { nargs = "?", desc = "Open React Native DevTools via local Metro [port]" })

vim.api.nvim_create_user_command("HermesAttach", function(opts)
    if dap.session() then
        vim.notify("Stop the active debug session first", vim.log.levels.WARN)
        return
    end
    dap.run(vim.tbl_extend("force", hermes, { port = opts.args }))
end, { nargs = "?", desc = "Attach nvim-dap to Hermes via local Metro [port]" })
