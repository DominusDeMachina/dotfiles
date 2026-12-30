-- F5 for Swift. Resolve the product before starting LLDB so a failed build cannot
-- accidentally launch an old binary. All commands run outside the editor thread.
local M = {}
local api, uv = vim.api, vim.uv
local busy, cancelled = false, {}

local function check_ready()
    if require("dap").session() then error("Another debug session is active", 0) end
end

local function await(start)
    local co = coroutine.running()
    start(vim.schedule_wrap(function(value)
        local ok, err = coroutine.resume(co, value)
        if not ok then
            busy = false
            if err ~= cancelled then vim.notify("Swift: " .. tostring(err), vim.log.levels.ERROR) end
        end
    end))
    return coroutine.yield()
end

local function run(dir, args, title)
    if title then vim.notify("Building " .. title .. " · Debug") end
    local result = await(function(done)
        vim.system(args, { cwd = dir, text = true, timeout = title and 1800000 or 180000 }, done)
    end)
    if result.code ~= 0 then
        local log = vim.trim((result.stdout or "") .. "\n" .. (result.stderr or ""))
        if #log > 320 then
            local buf = api.nvim_create_buf(false, true)
            vim.bo[buf].bufhidden = "wipe"
            api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(log, "\n", { plain = true }))
            vim.bo[buf].modifiable = false
            api.nvim_open_win(buf, false, { split = "below", height = 12 })
            log = "See the build log"
        end
        error(args[1] .. " failed (" .. result.code .. "). " .. log, 0)
    end
    return vim.trim(result.stdout or "")
end

local function choose(items, title, label)
    if #items == 0 then error("No available " .. title, 0) end
    if #items == 1 then return items[1] end
    local picked = await(function(done)
        vim.ui.select(items, { prompt = title, format_item = label or tostring }, done)
    end)
    if not picked then error(cancelled, 0) end
    return picked
end

local function project(file)
    -- Prefer the closest project, and the workspace over its member projects.
    for dir in vim.fs.parents(file) do
        if dir == vim.env.HOME or dir == "/" then break end
        local work, proj = {}, {}
        for name, kind in vim.fs.dir(dir) do
            if kind == "directory" then
                if name:match("%.xcworkspace$") then table.insert(work, name) end
                if name:match("%.xcodeproj$") then table.insert(proj, name) end
            end
        end
        if #work + #proj > 0 then
            return dir, choose(#work > 0 and work or proj, "Xcode project")
        end
        if uv.fs_stat(dir .. "/Package.swift") then return dir, "Package.swift" end
        if uv.fs_stat(dir .. "/.git") then break end
    end
    return vim.fs.dirname(file)
end

local function swiftpm(dir)
    local package = vim.json.decode(run(dir, { "swift", "package", "describe", "--type", "json" }))
    local products = {}
    for _, p in ipairs(package.products) do
        if type(p.type) == "table" and p.type.executable ~= nil then table.insert(products, p.name) end
    end
    local name = choose(products, "SwiftPM executable product")
    run(dir, { "swift", "build", "-c", "debug", "--product", name }, name)
    return run(dir, { "swift", "build", "-c", "debug", "--show-bin-path" }) .. "/" .. name
end

local function simulator(dir, minimum)
    local raw = run(dir, { "xcrun", "simctl", "list", "devices", "available", "-j" })
    local booted, available = {}, {}
    for runtime, devices in pairs(vim.json.decode(raw).devices) do
        local version = runtime:match("%.iOS%-(.+)$")
        if version then
            version = version:gsub("%-", ".")
            if not minimum or vim.version.ge(version, minimum) then
                for _, device in ipairs(devices) do
                    device.label = device.name .. " · iOS " .. version
                    table.insert(device.state == "Booted" and booted or available, device)
                end
            end
        end
    end
    local d = choose(#booted > 0 and booted or available, "iOS Simulator", function(v) return v.label end)
    if d.state ~= "Booted" then
        vim.notify("Booting " .. d.label)
        run(dir, { "xcrun", "simctl", "bootstatus", d.udid, "-b" })
    end
    return d
end

local function xcode(dir, name, config)
    local args = { "xcodebuild", name:match("%.xcworkspace$") and "-workspace" or "-project", name }
    local function command(extra) return vim.list_extend(vim.list_slice(args), extra) end
    local list = vim.json.decode(run(dir, command({ "-list", "-json" })))
    local schemes = vim.fn.uniq(vim.fn.sort((list.workspace or list.project).schemes or {}))
    local scheme = choose(schemes, "Xcode scheme")
    vim.list_extend(args, { "-scheme", scheme, "-configuration", "Debug" })
    local function settings(target)
        local raw = run(dir, command({ "-showBuildSettings", "-json" }))
        local apps = {}
        for _, record in ipairs(vim.json.decode(raw)) do
            local s = record.buildSettings
            if s and (not target or s.TARGET_NAME == target)
                and (s.PRODUCT_TYPE == "com.apple.product-type.application" or s.PRODUCT_TYPE == "com.apple.product-type.tool") then
                table.insert(apps, s)
            end
        end
        return choose(apps, "Xcode executable target", function(s) return s.TARGET_NAME end)
    end
    local s = settings()
    local platforms = s.SUPPORTED_PLATFORMS or s.PLATFORM_NAME
    local destinations = {}
    if platforms:find("iphonesimulator", 1, true) then table.insert(destinations, "iOS Simulator") end
    if platforms:find("macosx", 1, true) then table.insert(destinations, "macOS") end
    local device
    if choose(destinations, "Debug destination") == "iOS Simulator" then
        device = simulator(dir, s.IPHONEOS_DEPLOYMENT_TARGET)
        vim.list_extend(args, { "-sdk", "iphonesimulator", "-destination", "id=" .. device.udid })
    else
        vim.list_extend(args, { "-destination", "platform=macOS" })
    end
    s = settings(s.TARGET_NAME)
    -- Xcode can store a symlink spelling in DWARF, while Neovim opens the real path.
    local real = uv.fs_realpath(s.PROJECT_DIR)
    if real and real ~= s.PROJECT_DIR and vim.startswith(config.program, real .. "/") then
        config.sourceMap = { { s.PROJECT_DIR, real } }
    end
    run(dir, command({ "-quiet", "build" }), scheme)
    local binary = s.TARGET_BUILD_DIR .. "/" .. s.EXECUTABLE_PATH
    if vim.fn.executable(binary) ~= 1 then error("Missing executable: " .. binary, 0) end
    if not device then return binary end
    check_ready()
    local app = s.TARGET_BUILD_DIR .. "/" .. s.FULL_PRODUCT_NAME
    local id = run(dir, { "plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-", app .. "/Info.plist" })
    if id ~= s.PRODUCT_BUNDLE_IDENTIFIER or s.PLATFORM_NAME ~= "iphonesimulator" then
        error("Unexpected Simulator product", 0)
    end
    local dev = vim.env.DEVELOPER_DIR or run(dir, { "xcode-select", "-p" })
    local hub = vim.fs.dirname(dev) .. "/Applications/DeviceHub.app"
    local frontend = uv.fs_stat(hub) and hub or dev .. "/Applications/Simulator.app"
    if uv.fs_stat(frontend) then vim.system({ "open", "-g", "-a", frontend, "--args", "-CurrentDeviceUDID", device.udid }) end
    vim.notify("Installing " .. id .. " · " .. device.label)
    run(dir, { "xcrun", "simctl", "install", device.udid, app })
    check_ready()
    -- Only attach to the exact process just launched on this simulator.
    local installed = run(dir, { "xcrun", "simctl", "get_app_container", device.udid, id, "app" })
    local info = run(dir, { "xcrun", "simctl", "launch", "--wait-for-debugger", device.udid, id })
    config.pid = assert(tonumber(info:match(": (%d+)$")), "Simulator did not return a PID")
    config.request, config.stopOnEntry = "attach", false
    -- A failed attach must not leave the app suspended. Check both PID and path
    -- before terminating, and never touch a process that has already resumed.
    local pid = config.pid
    local expected = installed .. "/" .. s.EXECUTABLE_NAME
    local function cleanup()
        vim.system({ "ps", "-p", tostring(pid), "-o", "stat=,comm=" }, { text = true }, function(r)
            local state, path = vim.trim(r.stdout or ""):match("^(%S+)%s+(.+)$")
            if state and state:match("^T") and path == expected then
                vim.system({ "xcrun", "simctl", "terminate", device.udid, id })
            end
        end)
    end
    local dap = require("dap")
    dap.listeners.on_session.swift_simulator = function(_, session)
        if not session or session.config.pid ~= pid then return end
        dap.listeners.on_session.swift_simulator = nil
        session.on_close.swift_simulator = function()
            if not session.initialized then cleanup() end
        end
    end
    return binary
end

local function start(callback, config)
    local file = config.program
    if file == "" or vim.fn.filereadable(file) == 0 then error("Save the Swift file first", 0) end
    local dir, name = project(file)
    config.cwd = dir
    if name == "Package.swift" then
        config.program = swiftpm(dir)
    elseif name then
        config.program = xcode(dir, name, config)
    else
        local temp = vim.fn.tempname()
        vim.fs.mkdir(temp, { mode = 448 })
        local path = temp .. "/" .. vim.fn.fnamemodify(file, ":t:r")
        local cmd = { "swiftc", "-g", "-Onone", file, "-o", path }
        for _, line in ipairs(vim.fn.readfile(file)) do
            if line:match("^%s*@main%f[%W]") then
                table.insert(cmd, "-parse-as-library")
                break
            end
        end
        run(dir, cmd, vim.fs.basename(file))
        config.program = path
    end
    if vim.fn.executable(config.program) ~= 1 then error("Missing executable: " .. config.program, 0) end
    check_ready()
    config.type = "lldb"
    busy = false
    local adapter = vim.deepcopy(require("dap").adapters.lldb)
    adapter.options = { initialize_timeout_sec = 45 }
    callback(adapter)
end

function M.prepare(callback, config)
    if busy then return vim.notify("Swift build already in progress") end
    busy = true
    local ok, err = coroutine.resume(coroutine.create(start), callback, config)
    if not ok then
        busy = false
        if err ~= cancelled then vim.notify("Swift: " .. tostring(err), vim.log.levels.ERROR) end
    end
end

return M
