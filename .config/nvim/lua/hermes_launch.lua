-- Запуск dev-сборки из меню F5, с проверкой нативных изменений. К физическим устройствам не обращаемся.
local M = {}
local busy, cancelled = false, {}
local api, uv = vim.api, vim.uv

local function json_file(path)
    if vim.fn.filereadable(path) == 0 then return {} end
    local ok, data = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), "\n"))
    return ok and type(data) == "table" and data or {}
end

-- Дополнительные пункты видны только в JS/TS внутри React Native или Expo.
function M.configs(buf)
    local ft = vim.bo[buf].filetype
    if not vim.tbl_contains({ "javascript", "javascriptreact", "typescript", "typescriptreact" }, ft) then return {} end
    local file = api.nvim_buf_get_name(buf)
    local dir = file ~= "" and vim.fs.dirname(file) or vim.fn.getcwd()
    for _, path in ipairs(vim.fs.find("package.json", { path = dir, upward = true, limit = math.huge })) do
        local pkg = json_file(path)
        local deps = pkg.dependencies or {}
        local dev = pkg.devDependencies or {}
        if deps["react-native"] or dev["react-native"] or deps.expo or dev.expo then
            local root = vim.fs.dirname(path)
            local function config(platform, device)
                return { name = "React Native: launch on " .. device, type = "hermes", request = "attach",
                    hermesLaunch = { platform = platform, root = root } }
            end
            return { config("ios", "iOS Simulator"), config("android", "Android Emulator") }
        end
    end
    return {}
end

-- Команды, выбор из списка и ожидание Metro не блокируют редактор.
local function await(start)
    local co = coroutine.running()
    start(vim.schedule_wrap(function(result)
        local ok, err = coroutine.resume(co, result)
        if not ok then
            busy = false
            if err ~= cancelled then vim.notify("Hermes: " .. tostring(err), vim.log.levels.WARN) end
        end
    end))
    return coroutine.yield()
end

local function run(argv, opts, optional)
    local result = await(function(done)
        vim.system(argv, vim.tbl_extend("force", { text = true, timeout = 10000 }, opts or {}), done)
    end)
    if result.code ~= 0 and not optional then
        local msg = vim.trim(result.stderr or "")
        if msg == "" then msg = vim.trim(result.stdout or "") end
        error(msg ~= "" and msg:sub(1, 450) or argv[1] .. " failed (" .. result.code .. ")", 0)
    end
    return vim.trim(result.stdout or ""), result.code
end

local function choose(list, prompt, force)
    if #list == 0 then error("No options available. " .. prompt, 0) end
    if #list == 1 and not force then return list[1] end
    local item = await(function(done)
        vim.ui.select(list, { prompt = prompt, format_item = function(v) return v.label end }, done)
    end)
    if not item then error(cancelled, 0) end
    return item
end

local function wait_for(seconds, check, message)
    local deadline = uv.hrtime() + seconds * 1e9
    repeat
        local result = check()
        if result then return result end
        await(function(done) vim.defer_fn(done, 400) end)
    until uv.hrtime() >= deadline
    error(message, 0)
end

local function ios_device()
    local raw = run({ "xcrun", "simctl", "list", "devices", "available", "-j" })
    local booted, available = {}, {}
    for runtime, devices in pairs(vim.json.decode(raw).devices) do
        local version = runtime:match("%.iOS%-(.+)$")
        if version then
            for _, d in ipairs(devices) do
                d.label = d.name .. " · iOS " .. version:gsub("%-", ".")
                local list = d.state == "Booted" and booted or available
                list[#list + 1] = d
            end
        end
    end
    local d = choose(#booted > 0 and booted or available, "iOS Simulator")
    if d.state ~= "Booted" then
        vim.notify("Booting " .. d.label)
        run({ "xcrun", "simctl", "bootstatus", d.udid, "-b" }, { timeout = 150000 })
    end
    local plist = run({ "xcrun", "simctl", "listapps", d.udid })
    local json = run({ "plutil", "-convert", "json", "-o", "-", "--", "-" }, { stdin = plist })
    local apps = {}
    for id, info in pairs(vim.json.decode(json)) do
        if info.ApplicationType == "User" then apps[id] = info.CFBundleName or id end
    end
    return { udid = d.udid, name = d.name, apps = apps }
end

local function adb(serial, ...)
    return run({ "adb", "-s", serial, ... })
end

local function running_emulators()
    local list = {}
    local output = run({ "adb", "devices" })
    for serial in output:gmatch("\n(emulator%-%d+)%s+device") do
        local name = adb(serial, "emu", "avd", "name"):match("^[^\r\n]+")
        list[#list + 1] = { serial = serial, name = name, label = name .. " · " .. serial }
    end
    return list
end

local function android_device()
    local list, d = running_emulators()
    if #list > 0 then
        d = choose(list, "Android Emulator")
    else
        local avds = {}
        local names = run({ "emulator", "-list-avds" })
        for name in names:gmatch("[^\r\n]+") do avds[#avds + 1] = { label = name } end
        local avd = choose(avds, "Android Virtual Device").label
        vim.notify("Booting " .. avd)
        if vim.fn.jobstart({ "emulator", "-avd", avd }, { detach = true }) <= 0 then error("Cannot start " .. avd, 0) end
        d = wait_for(100, function()
            for _, item in ipairs(running_emulators()) do if item.name == avd then return item end end
        end, "Emulator did not start: " .. avd)
    end
    local function prop(key) return adb(d.serial, "shell", "getprop", key) end
    wait_for(120, function() return prop("sys.boot_completed") == "1" end, "Android is still booting")
    if prop("ro.kernel.qemu") ~= "1" then error("Expected an Android Emulator", 0) end
    local apps = {}
    local packages = adb(d.serial, "shell", "pm", "list", "packages", "-3", "--user", "current")
    for id in packages:gmatch("package:([%w_.]+)") do apps[id] = id:match("([^.]+)$") end
    return { serial = d.serial, avd = d.name, name = prop("ro.product.model"), apps = apps }
end

-- Для вариантов сборки с разными ID оставляем явный выбор из установленных приложений.
local function app_id(d, root, pkg, expo)
    local config = json_file(root .. "/app.json")
    local platform = d.udid and "ios" or "android"
    local field = d.udid and "bundleIdentifier" or "package"
    local id = vim.tbl_get(config, "expo", platform, field)
    if id and d.apps[id] then return id end
    local name = (config.name or vim.tbl_get(config, "expo", "slug") or pkg.name or ""):lower()
    local all, matches = {}, {}
    for app, display in pairs(d.apps) do
        local row = { id = app, label = display .. " · " .. app }
        all[#all + 1] = row
        if display:lower() == name or app:lower():match("([^.]+)$") == name then matches[#matches + 1] = row end
    end
    if #matches == 1 then return matches[1].id end
    local go = d.udid and "host.exp.Exponent" or "host.exp.exponent"
    if expo and d.apps[go] and not id and #matches == 0 then return go end
    if #all == 0 then error("Install a debug build on " .. d.name .. " first", 0) end
    table.sort(all, function(a, b) return a.label < b.label end)
    return choose(all, "Installed debug app · " .. d.name, true).id
end

local function http(url)
    return run({ "/usr/bin/curl", "-q", "--noproxy", "*", "-sS", "-f", "-i", "--max-time", "2",
        "--max-filesize", "1048576", url }, nil, true)
end

local function ensure_metro(root, pkg, expo, go, port, base)
    local function ready()
        local result, code = http(base .. "/status")
        if code == 7 then return false end
        local headers, body = result:match("^(.-)\n\n(.*)$")
        if code ~= 0 or body ~= "packager-status:running" then
            error("Port " .. port .. " is busy or Metro is not responding", 0)
        end
        local _, last = headers:lower():find("\nx-react-native-project-root:", 1, true)
        local project = last and headers:match("[ \t]*([^\n]+)", last + 1)
        if project then
            local claimed = vim.uri.decode(project)
            if (uv.fs_realpath(claimed) or claimed) ~= (uv.fs_realpath(root) or root) then
                error("Metro " .. port .. " belongs to another project: " .. claimed, 0)
            end
        end
        return true
    end
    if ready() then return end
    local start = vim.tbl_get(pkg, "scripts", "start")
    local cli = expo and "expo" or "react-native"
    local bin = vim.fs.find("node_modules/.bin/" .. cli, { path = root, upward = true })[1]
    local cmd
    if start and start ~= "react-native start" and start ~= "expo start" then
        local manager = (pkg.packageManager or ""):match("^([%w]+)@")
        if not manager then
            manager = uv.fs_stat(root .. "/yarn.lock") and "yarn" or uv.fs_stat(root .. "/pnpm-lock.yaml") and "pnpm" or "npm"
        end
        if not vim.tbl_contains({ "npm", "yarn", "pnpm", "bun" }, manager) then error("Start Metro first", 0) end
        choose({ { label = manager .. " run start · " .. start } }, "Start project Metro?", true)
        cmd = { manager, "run", "start" }
    elseif not bin then
        error("Missing local " .. cli .. " CLI. Start Metro for " .. root .. " first", 0)
    elseif expo then
        cmd = { bin, "start", "--localhost", "--port", port }
        if go then cmd[#cmd + 1] = "--go" end
    else
        cmd = { bin, "start", "--host", "127.0.0.1", "--port", port, "--no-interactive" }
    end
    vim.notify("Starting Metro · " .. port)
    local exit, last_error
    local job = vim.fn.jobstart(cmd, {
        cwd = root, env = { RCT_METRO_PORT = port, CI = "1" },
        on_stderr = function(_, lines)
            for _, line in ipairs(lines) do if line ~= "" then last_error = line end end
        end,
        on_exit = function(_, code) exit = code end,
    })
    if job <= 0 then error("Cannot start Metro from " .. root, 0) end
    wait_for(60, function()
        if exit then error("Metro exited: " .. (last_error or exit), 0) end
        return ready()
    end, "Metro did not start on port " .. port)
end

local function launch(d, id, port, go)
    local host = "127.0.0.1:" .. port
    local url = "exp://" .. host
    if d.udid then
        -- Xcode поставляет либо DeviceHub, либо Simulator. Запуск через simctl
        -- работает также без графической оболочки.
        local dev = vim.env.DEVELOPER_DIR or run({ "xcode-select", "-p" })
        local hub = vim.fs.dirname(dev) .. "/Applications/DeviceHub.app"
        local ui = uv.fs_stat(hub) and hub or dev .. "/Applications/Simulator.app"
        if uv.fs_stat(ui) then
            run({ "open", "-g", "-a", ui, "--args", "-CurrentDeviceUDID", d.udid }, nil, true)
        end
        if go then
            run({ "xcrun", "simctl", "openurl", d.udid, url })
        else
            run({ "xcrun", "simctl", "launch", d.udid, id, "-RCT_jsLocation", host, "-RCT_packager_scheme", "http" },
                { env = { SIMCTL_CHILD_RCT_METRO_PORT = port } })
        end
        return
    end
    local tcp = "tcp:" .. port
    local routes = adb(d.serial, "reverse", "--list")
    local dest = routes:match("%s" .. tcp .. "%s+(%S+)")
    if dest and dest ~= tcp then error("Android port " .. port .. " is already forwarded to " .. dest, 0) end
    if not dest then adb(d.serial, "reverse", "--no-rebind", tcp, tcp) end
    local action = go and { "-a", "android.intent.action.VIEW", "-d", url }
        or { "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER" }
    -- Явный компонент запускает даже закрытое приложение и учитывает нестандартный Activity.
    local intent = vim.list_extend(vim.list_slice(action), { "-p", id })
    local info = adb(d.serial, "shell", "cmd", "package", "resolve-activity", "--brief", "--user", "current", unpack(intent))
    local component = info:match("([%w_.]+/[%w_.$]+)$")
    if not component or not vim.startswith(component, id .. "/") then error("No launch activity for " .. id, 0) end
    vim.list_extend(action, { "-n", vim.fn.shellescape(component) })
    -- После замены APK первый запуск иногда превышает обычный таймаут adb.
    local output = run({ "adb", "-s", d.serial, "shell", "am", "start", "-W", "--user", "current",
        unpack(action) }, { timeout = 60000 })
    if output:find("Error:", 1, true) or output:find("Status: timeout", 1, true) then error(output, 0) end
end

-- Дожидаемся страницы именно этого приложения, сохраняя прежний выбор для обычного Attach.
local function start(spec, port, targets, done)
    local pkg = json_file(spec.root .. "/package.json")
    local expo = vim.tbl_get(pkg, "dependencies", "expo") or vim.tbl_get(pkg, "devDependencies", "expo")
    local d = spec.platform == "ios" and ios_device() or android_device()
    -- Идентификатор из нативного проекта важнее совпадения имени с чужой сборкой.
    local plan = require("hermes_build").plan({
        root = spec.root, port = port, device = d, run = run, await = await,
        choose = choose, json = json_file, adb = adb,
    })
    local id
    if plan then id = plan.id else id = app_id(d, spec.root, pkg, expo) end
    local go = id and id:lower() == "host.exp.exponent"
    local base = "http://127.0.0.1:" .. port
    ensure_metro(spec.root, pkg, expo, go, port, base)
    if plan then id = plan.ensure() end
    if require("dap").session() then error("Another debug session is active", 0) end
    local function candidates()
        local result, code = http(base .. "/json/list")
        if code ~= 0 then return {} end
        local pages = targets(result:match("\n\n(.*)$") or "") or {}
        local matches = {}
        for _, p in ipairs(pages) do
            local device = p.deviceName or ""
            if p.appId == id and (device == d.name or (d.serial and vim.startswith(device, d.name .. " - "))) then
                matches[#matches + 1] = { label = device .. " · " .. p.id, page = p }
            end
        end
        return matches
    end
    local before = {}
    for _, item in ipairs(candidates()) do before[item.page.id] = true end
    vim.notify("Launching " .. id .. " · " .. d.name)
    launch(d, id, port, go)
    local choice = wait_for(60, function()
        local matches = candidates()
        if #matches == 0 then return end
        local fresh = vim.tbl_filter(function(item) return not before[item.page.id] end, matches)
        return choose(#fresh > 0 and fresh or matches, "Hermes · " .. id)
    end, "No Hermes target for " .. id .. " on Metro " .. port .. ". Check the build and its Metro port.")
    if require("dap").session() then error("Another debug session is active", 0) end
    busy = false
    done(choice.page, base, spec.root)
end

function M.start(spec, port, targets, done)
    if busy then return vim.notify("Hermes launch already in progress") end
    busy = true
    local co = coroutine.create(start)
    local ok, err = coroutine.resume(co, spec, port, targets, done)
    if not ok then
        busy = false
        if err ~= cancelled then vim.notify("Hermes: " .. tostring(err), vim.log.levels.WARN) end
    end
end

return M
