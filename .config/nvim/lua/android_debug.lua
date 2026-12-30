-- Android Gradle Plugin выбирает APK, IntelliJ LSP подключается к ART через JDWP.
local M = {}
local api, uv = vim.api, vim.uv
local dap = require("dap")
local pending, cancelled = nil, {}
local script = vim.fn.stdpath("config") .. "/scripts/android-debug.gradle"

-- Сборка может содержать JVM-библиотеки и Android-модули с разными source sets.
local function has_manifest(dir)
    if uv.fs_stat(dir .. "/src/main/AndroidManifest.xml") then return true end
    if not uv.fs_stat(dir .. "/src") then return false end
    for name in vim.fs.dir(dir .. "/src") do
        if not name:match("^test") and not name:match("^androidTest")
            and uv.fs_stat(dir .. "/src/" .. name .. "/AndroidManifest.xml") then return true end
    end
    return false
end

-- Сервер стартует как при открытии исходника, так и при запуске nvim из каталога сборки.
local function android_workspace(root)
    if not (uv.fs_stat(root .. "/settings.gradle") or uv.fs_stat(root .. "/settings.gradle.kts")
        or uv.fs_stat(root .. "/build.gradle") or uv.fs_stat(root .. "/build.gradle.kts")) then return false end
    if has_manifest(root) or has_manifest(root .. "/app") then return true end
    local file = api.nvim_buf_get_name(0)
    if vim.startswith(file, root .. "/") then
        local dir = vim.fs.root(file, { { "build.gradle", "build.gradle.kts" } })
        if dir and has_manifest(dir) then return true end
    end
    -- Вложенные модули ищем только в каталогах проекта, без зависимостей и результатов сборки.
    local function descend(path)
        local name = vim.fs.basename(path)
        return not name:match("^%.") and name ~= "src" and name ~= "build" and name ~= "node_modules"
    end
    for path, kind in vim.fs.dir(root, { depth = 3, skip = descend }) do
        if kind == "directory" and descend(path) then
            local dir = root .. "/" .. path
            if (uv.fs_stat(dir .. "/build.gradle") or uv.fs_stat(dir .. "/build.gradle.kts"))
                and has_manifest(dir) then return true end
        end
    end
    return false
end

-- В ART асинхронный JDI теряет ссылки на объекты, а JVM-помощник BatchEvaluatorServer недоступен.
-- Добавляем параметры только при создании клиента Android, не меняя общую настройку IntelliJ.
local configured = false
function M.setup_intellij()
    if configured then return end
    local client = require("intellij-lsp.client")
    local config = client.config
    client.config = function(root, opts, ...)
        if android_workspace(root) then
            local args = vim.list_extend(vim.list_slice(opts.jvm_args or {}), {
                "-Ddebugger.async.jdi=false", "-Ddebugger.batch.evaluation=false",
            })
            opts = vim.tbl_extend("force", opts, { jvm_args = args })
        end
        return config(root, opts, ...)
    end
    configured = true

    -- Пока IntelliJ не вычислил строку, оставляем видимыми тип объекта и ссылку для Enter.
    dap.listeners.before.variables.android = function(session, err, response)
        if session.config.type ~= "android_jvm" or err or not response then return end
        for _, v in ipairs(response.variables or {}) do
            if (v.variablesReference or 0) > 0 and v.type and
                (v.value == "" or v.value == "Collecting data…" or v.value == '"Collecting data…"') then
                v.value = v.type
            end
        end
    end
end

-- Не перехватываем обычные JVM-модули и локальные тесты Gradle.
function M.config(buf)
    local file = api.nvim_buf_get_name(buf)
    if not (file:match("%.kt$") or file:match("%.java$")) then return end
    local dir = vim.fs.root(buf, { { "build.gradle", "build.gradle.kts" } })
    if not dir or file:sub(#dir + 1):match("^/src/test[^/]*/") then return end
    if not has_manifest(dir) then return end
    local root = vim.fs.root(dir, { { "settings.gradle", "settings.gradle.kts" } }) or vim.fs.root(dir, "gradlew") or dir
    return { type = "android_jvm", request = "attach", name = "Android: build and debug on Emulator",
        cwd = root, file = file }
end

-- Вся подготовка асинхронна. После отмены не переходим к следующему шагу.
local function check_cancel()
    if not pending or pending.cancel or dap.session() then error(cancelled, 0) end
end

local function await(start)
    check_cancel()
    local co, job = coroutine.running(), pending
    start(vim.schedule_wrap(function(value)
        if pending == job then
            local ok, err = coroutine.resume(co, value)
            if not ok then error(err) end
        end
    end))
    return coroutine.yield()
end

local function run(argv, opts, optional)
    local res = await(function(done)
        vim.system(argv, vim.tbl_extend("force", { text = true, timeout = 15000 }, opts or {}), done)
    end)
    local out = vim.trim(res.stdout or "")
    if res.code ~= 0 and not optional then
        local msg = vim.trim(res.stderr or "")
        if msg == "" then msg = out end
        error(msg ~= "" and msg:sub(1, 900) or argv[1] .. " failed (" .. res.code .. ")", 0)
    end
    if res.code == 0 then return out end
end

local function wait_for(seconds, check, message)
    local until_ns = uv.hrtime() + seconds * 1e9
    repeat
        check_cancel()
        local value = check()
        if value then return value end
        await(function(done) vim.defer_fn(done, 350) end)
    until uv.hrtime() >= until_ns
    error(message, 0)
end

local function choose(items, prompt)
    check_cancel()
    if #items == 1 then return items[1] end
    local item = await(function(done)
        vim.ui.select(items, { prompt = prompt, format_item = function(v) return v.label end }, done)
    end)
    if not item then error(cancelled, 0) end
    return item
end

-- Список формирует модель вариантов AGP, включая flavors и applicationIdSuffix.
local function build(config)
    local wrapper = config.cwd .. "/gradlew"
    assert(vim.fn.filereadable(wrapper) == 1, "No Gradle wrapper in " .. config.cwd)
    local function gradle(args)
        return run(vim.list_extend({ "sh", wrapper, "--console=plain" }, args), { cwd = config.cwd, timeout = 900000 })
    end
    vim.notify("Android · Reading Gradle variants…")
    local output = gradle({ "-q", "--no-configuration-cache", "--no-configure-on-demand", "-I", script, ":nvimAndroidTargets" })
    local targets, own = {}, {}
    local module = vim.fs.root(config.file, { { "build.gradle", "build.gradle.kts" } })
    for json in output:gmatch("NVIM_ANDROID ([^\r\n]+)") do
        local t = vim.json.decode(json)
        t.label = t.projectPath .. " · " .. t.variant .. " · " .. t.applicationId
        table.insert(targets, t)
        if module and uv.fs_realpath(module) == uv.fs_realpath(t.projectDir) then
            table.insert(own, t)
        end
    end
    assert(#targets > 0, "No debuggable Android application variant in this Gradle project")
    local target = choose(#own > 0 and own or targets, "Android module and variant")
    assert(target.applicationId:match("^[%w_.]+$") and target.assembleTask:match("^:"), "Invalid Android target")
    vim.notify("Android · " .. target.assembleTask)
    gradle({ target.assembleTask })
    return target
end

local function adb(serial, ...)
    return run({ "adb", "-s", serial, ... })
end

-- Физические устройства не участвуют даже при единственном подключении.
local function running()
    local items = {}
    for serial in run({ "adb", "devices" }):gmatch("\n(emulator%-%d+)%s+device") do
        local name = adb(serial, "emu", "avd", "name"):match("^[^\r\n]+")
        if name then table.insert(items, { serial = serial, name = name, label = name .. " · " .. serial }) end
    end
    return items
end

local function emulator()
    local list = running()
    local device
    if #list > 0 then
        device = choose(list, "Android Emulator")
    else
        local avds = {}
        for name in run({ "emulator", "-list-avds" }):gmatch("[^\r\n]+") do
            table.insert(avds, { label = name })
        end
        assert(#avds > 0, "No AVD found. Create one in Android Studio > Device Manager")
        local avd = choose(avds, "Android Virtual Device").label
        check_cancel()
        vim.notify("Android · Booting " .. avd)
        assert(vim.fn.jobstart({ "emulator", "-avd", avd }, { detach = true }) > 0, "Cannot start " .. avd)
        device = wait_for(100, function()
            for _, d in ipairs(running()) do if d.name == avd then return d end end
        end, "Emulator did not start")
    end
    local serial = device.serial
    wait_for(150, function() return adb(serial, "shell", "getprop", "sys.boot_completed") == "1" end, "Boot timed out")
    assert(adb(serial, "shell", "getprop", "ro.kernel.qemu") == "1", "Expected an Android Emulator")
    return serial, device.name
end

-- Не берём случайный APK из каталога предыдущей сборки.
local function apk(target, serial)
    local meta = vim.json.decode(table.concat(vim.fn.readfile(target.apkDir .. "/output-metadata.json"), "\n"))
    assert(meta.artifactType.type == "APK" and meta.applicationId == target.applicationId
        and meta.variantName == target.variant, "APK metadata does not match the selected variant")
    local abi = adb(serial, "shell", "getprop", "ro.product.cpu.abi")
    local universal, specific
    for _, item in ipairs(meta.elements) do
        local filters = item.filters or {}
        if #filters == 0 then
            assert(not universal, "Ambiguous APK output")
            universal = item.outputFile
        elseif #filters == 1 and filters[1].filterType == "ABI" and filters[1].value == abi then
            assert(not specific, "Ambiguous APK for " .. abi)
            specific = item.outputFile
        end
    end
    local name = specific or universal
    assert(name and name:match("^[^/]+%.apk$"), "Expected one universal APK or ABI APK for " .. abi)
    return target.apkDir .. "/" .. name
end

-- Удаляем только собственный проброс и только пока он указывает на тот же PID.
local function cleanup(job, failed)
    if job.cleaned then return end
    job.cleaned = true
    if job.exit then pcall(api.nvim_del_autocmd, job.exit) end
    if not job.started then return end
    local function call(...)
        local res = vim.system({ "adb", "-s", job.serial, ... }, { text = true, timeout = 2000 }):wait()
        return vim.trim(res.stdout or "")
    end
    if job.port then
        local port = "tcp:" .. job.port
        local entry = job.serial .. " " .. port .. " jdwp:" .. job.pid
        for line in call("forward", "--list"):gmatch("[^\r\n]+") do
            if line == entry then call("forward", "--remove", port) end
        end
    end
    if failed and (not job.pid or call("shell", "pidof", job.process) == job.pid)
        and call("emu", "avd", "name"):match("^[^\r\n]+") == job.avd then
        call("shell", "am", "force-stop", "--user", "current", job.id)
    end
end

local function launch(job, config, done)
    local buf = vim.fn.bufnr(config.file)
    assert(buf > 0 and not vim.bo[buf].modified, "Save and open the source file before debugging")
    local tick = api.nvim_buf_get_changedtick(buf)
    local progress = require("intellij-lsp.progress")
    vim.notify("Android · Checking IntelliJ project import…")
    local client = wait_for(180, function()
        local c = vim.lsp.get_clients({ bufnr = buf, name = "intellij" })[1]
        local state = c and progress.import_state(c.id)
        if state and (state.phase == "FAILED" or state.phase == "CANCELLED") then
            error("Gradle import failed. See :IntellijLspOutput", 0)
        end
        if c and progress.is_ready(c.id) then return c end
    end, "IntelliJ import timed out. See :IntellijLspOutput")
    assert(dap.adapters.intellij_jvm, "IntelliJ DAP is unavailable")
    local target = build(config)
    local serial, avd = emulator()
    local id = target.applicationId
    local path = apk(target, serial)
    assert(not client:is_stopped() and api.nvim_buf_get_changedtick(buf) == tick,
        "Source or project changed while building. Press F5 again")
    assert(adb(serial, "emu", "avd", "name"):match("^[^\r\n]+") == avd, "Selected emulator changed")
    vim.notify("Android · Installing " .. id .. " on " .. serial)
    local result = run({ "adb", "-s", serial, "install", "-r", "-t", "--user", "current", path }, { timeout = 180000 })
    assert(result:find("Success", 1, true), result)
    local info = adb(serial, "shell", "cmd", "package", "resolve-activity", "--user", "current",
        "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-p", id)
    local activity = info:match("ActivityInfo:%s+name=([%w_.$]+)")
    assert(activity and info:match("packageName=([%w_.]+)") == id, "No launcher activity for " .. id)
    local component = id .. "/" .. activity
    local process = info:match("processName=([%w_.:]+)") or id
    assert(process == id or vim.startswith(process, id .. ":"), "Unsupported shared process " .. process)
    -- -D ждёт JDWP с первой строки. Не используем постоянную настройку debug-app.
    local output = adb(serial, "shell", "am", "start", "-D", "--user", "current", "-n", "'" .. component .. "'")
    assert(not output:find("Error", 1, true), output)
    job.serial, job.avd, job.id, job.process, job.started = serial, avd, id, process, true
    job.pid = wait_for(25, function()
        local pid = run({ "adb", "-s", serial, "shell", "pidof", process }, nil, true)
        return pid and pid:match("^%d+$")
    end, "No running process for " .. process)
    job.port = tonumber(adb(serial, "forward", "tcp:0", "jdwp:" .. job.pid))
    assert(job.port, "Could not forward JDWP")
    config.port, config.intellijClientId = job.port, client.id
    -- Порт DAP создаёт сам плагин. Отдельный тип сессии сохраняет штатные панели Neovim.
    vim.notify("Android · Attaching to " .. id)
    local adapter = await(function(resume)
        local answered = false
        dap.adapters.intellij_jvm(function(value)
            if not answered then answered = true; resume(value) end
        end, config)
        vim.defer_fn(function() if not answered then answered = true; resume(nil) end end, 30000)
    end)
    assert(adapter, "IntelliJ debug server did not start")
    check_cancel()
    done(adapter)
    local session = dap.session()
    assert(session and session.config.port == job.port, "DAP session did not start")
    job.session = session
    session.on_close.android = vim.schedule_wrap(function() cleanup(job, not session.initialized) end)
end

-- Shift+F5 останавливает цепочку после текущей команды, не прерывая Gradle и adb install.
function M.cancel()
    if not pending then return false end
    pending.cancel = true
    vim.notify("Android · Cancelling launch…")
    return true
end

function M.prepare(done, config)
    if pending then return vim.notify("Android launch already in progress") end
    local job = { cancel = false }
    pending = job
    job.exit = api.nvim_create_autocmd("VimLeavePre", { once = true, callback = function()
        cleanup(job, not (job.session and job.session.initialized))
    end })
    coroutine.wrap(function()
        local ok, err = pcall(launch, job, config, done)
        pending = nil
        if ok then return end
        cleanup(job, true)
        if err ~= cancelled then vim.notify("Android · " .. tostring(err), vim.log.levels.ERROR) end
    end)()
end

-- В ART одно зависшее toString() у View может сорвать весь ответ variables.
-- Запрашиваем локальные переменные независимо, начиная со следующего свободного индекса.
function M.locals(session, scope, refresh)
    local frame = session.current_frame
    local next_index, rows, last, queued = 0, {}, nil, false
    local seen = {}
    scope.expensive, scope.variables = true, {}
    local function active()
        return session == dap.session() and session.stopped_thread_id and session.current_frame == frame
    end
    local function render()
        queued = false
        if not active() or last == 0 then return end
        local vars = {}
        for i = 0, (last or next_index) - 1 do
            local var = rows[i]
            if var then table.insert(vars, var) end
        end
        scope.variables = vars
        refresh()
    end
    local function read()
        if last or not active() or (scope.namedVariables and next_index >= scope.namedVariables) then return end
        local i = next_index
        next_index = i + 1
        local params = { variablesReference = scope.variablesReference, start = i, count = 1 }
        session:request("variables", params, function(err, response)
            if not active() then return end
            local vars = response and response.variables
            local var = vars and vars[1]
            -- Если адаптер не поддерживает постраничную выдачу, оставляем его единый ответ.
            if vars and #vars > 1 then
                if last ~= 0 then
                    last = 0
                    for _, v in ipairs(vars) do v.parent = scope end
                    scope.variables = vars
                    refresh()
                end
                return
            end
            if err then
                var = { name = "[" .. i .. "]", value = "<unavailable>", variablesReference = 0 }
            elseif not var then
                last = math.min(last or i, i)
                return
            end
            if seen[var.name] then return end
            seen[var.name] = true
            var.parent, rows[i] = scope, var
            if not queued then
                queued = true
                vim.defer_fn(render, 50)
            end
            if not err then read() end
        end)
    end
    for _ = 1, 6 do read() end
end

return M
