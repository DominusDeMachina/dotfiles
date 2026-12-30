-- Определяем точный ID до запуска Metro. Собираем при первой установке и изменениях нативных исходников.
local M = {}
local api, uv = vim.api, vim.uv

local function files(dir, pattern)
    return vim.fn.globpath(vim.fn.fnameescape(dir), pattern, false, true)
end

local function pick(paths, prompt, choose)
    local list = {}
    for _, path in ipairs(paths) do
        list[#list + 1] = { path = path, label = vim.fs.basename(path) }
    end
    return choose(list, prompt).path
end

-- Прогресс показываем в отдельной панели. Не закрываем журнал при ошибке сборки.
local function build(ctx, title, argv, dir, env)
    local origin = api.nvim_get_current_win()
    vim.cmd("botright 12new")
    local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    vim.wo[win].number, vim.wo[win].relativenumber = false, false
    vim.wo[win].winbar = " Hermes  /  " .. title:gsub("%%", "%%%%")
    vim.bo[buf].bufhidden, vim.bo[buf].buflisted = "wipe", false
    local exit = ctx.await(function(done)
        local ok, job = pcall(vim.fn.jobstart, argv, {
            cwd = dir, env = env, term = true,
            on_exit = function(_, code) done(code) end,
        })
        if api.nvim_win_is_valid(origin) then api.nvim_set_current_win(origin) end
        if not ok or job <= 0 then done(-1) end
    end)
    if exit ~= 0 then error(title .. " failed (" .. exit .. "). See the build panel.", 0) end
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then api.nvim_win_close(win, true) end
end

-- Снимок хранится вне проекта. В одном слоте устройства может стоять только один
-- вариант с данным ID. При смене установки извне старый снимок больше не применим.
local function sync(ctx, id, variant_name, prepare, compile)
    local d = ctx.device
    local platform = d.udid and "ios" or "android"
    local function installed()
        if d.udid then
            local path, code = ctx.run({ "xcrun", "simctl", "get_app_container", d.udid, id, "app" }, nil, true)
            if code == 0 then return path end
        else
            local avd = ctx.adb(d.serial, "emu", "avd", "name"):match("^[^\r\n]+")
            if avd ~= d.avd then error("Android Emulator changed during launch", 0) end
            local path, code = ctx.run({ "adb", "-s", d.serial, "shell", "pm", "path", "--user", "current", id }, nil, true)
            if code == 0 and vim.startswith(path, "package:") then return path end
        end
    end
    local function snapshot()
        local script = vim.fn.stdpath("config") .. "/scripts/hermes-native.cjs"
        local raw = ctx.run({ "node", script, platform }, { cwd = ctx.root, timeout = 60000 })
        return vim.json.decode(raw)
    end

    local cache = vim.fn.stdpath("state") .. "/hermes-builds"
    local key = vim.fn.sha256(vim.json.encode({ platform, d.udid or d.avd, id }))
    local file = cache .. "/" .. key .. ".json"
    local project = vim.fn.sha256(uv.fs_realpath(ctx.root) or ctx.root)
    local prev, current = ctx.json(file), snapshot()
    local before = installed()
    if not before and d.apps[id] then error("Cannot verify installed app: " .. id, 0) end
    local function remember(path)
        current.project, current.variant, current.app = project, variant_name, vim.fn.sha256(path)
        vim.fs.mkdir(cache, { parents = true, mode = 448 })
        local tmp = file .. "." .. vim.fn.getpid()
        vim.fn.writefile({ vim.json.encode(current) }, tmp)
        assert(uv.fs_rename(tmp, file))
    end

    if before then
        if prev.project ~= project or prev.app ~= vim.fn.sha256(before) or not prev.source then
            -- Чужую или более старую установку при первом знакомстве не заменяем.
            remember(before)
            vim.notify("Tracking native changes · " .. id)
            return id
        end
        if prev.source == current.source and prev.variant == variant_name then return id end
        vim.notify("Native changes · rebuilding " .. id)
    end

    if prepare and prepare(prev.pods ~= nil and prev.pods ~= current.pods) then current = snapshot() end
    local product = compile()
    if snapshot().source ~= current.source then error("Native files changed during build. Run F5 again.", 0) end
    if installed() ~= before then error("App changed during build. Run F5 again.", 0) end
    if require("dap").session() then error("Another debug session is active", 0) end
    vim.notify((before and "Updating " or "Installing ") .. id .. " · " .. d.name)
    if d.udid then
        ctx.run({ "xcrun", "simctl", "install", d.udid, product }, { timeout = 120000 })
    else
        local result = ctx.run({ "adb", "-s", d.serial, "install", before and "-r" or "-R",
            "-t", "--user", "current", product }, { timeout = 120000 })
        if not result:find("Success", 1, true) then error(result, 0) end
    end
    local after = installed()
    if not after then error("Cannot verify installation of " .. id, 0) end
    remember(after)
    return id
end

local function ios(ctx, dir)
    local projects = files(dir, "*.xcodeproj")
    if #projects == 0 then return end
    local project = pick(projects, "Xcode project", ctx.choose)
    local name = vim.fn.fnamemodify(project, ":t:r")
    local schemes = files(project, "xcshareddata/xcschemes/*.xcscheme")
    if #schemes > 0 then
        local scheme = pick(schemes, "Debug scheme", ctx.choose)
        name = vim.fn.fnamemodify(scheme, ":t:r")
    end
    local env = { RCT_NO_LAUNCH_PACKAGER = "1", RCT_METRO_PORT = ctx.port }
    local function settings()
        local workspaces = files(dir, "*.xcworkspace")
        local work = #workspaces > 0 and pick(workspaces, "Xcode workspace", ctx.choose) or nil
        local args = { "xcodebuild", work and "-workspace" or "-project", work or project,
            "-scheme", name, "-configuration", "Debug", "-sdk", "iphonesimulator",
            "-destination", "id=" .. ctx.device.udid }
        local query = vim.list_extend(vim.list_slice(args), { "-showBuildSettings", "-json" })
        local raw = ctx.run(query, { cwd = dir, env = env, timeout = 120000 })
        local apps = {}
        for _, record in ipairs(vim.json.decode(raw)) do
            local s = record.buildSettings
            if s and s.PRODUCT_TYPE == "com.apple.product-type.application" then
                apps[#apps + 1] = { label = s.PRODUCT_BUNDLE_IDENTIFIER, settings = s }
            end
        end
        local s = ctx.choose(apps, "iOS app target").settings
        return s.PRODUCT_BUNDLE_IDENTIFIER, args, s.TARGET_BUILD_DIR .. "/" .. s.FULL_PRODUCT_NAME
    end

    local podfile = uv.fs_stat(dir .. "/Podfile")
    local needs_pods = podfile and not uv.fs_stat(dir .. "/Pods/Manifest.lock")
    local id, args, product
    -- У чистого проекта до pod install может ещё не быть ни workspace, ни xcconfig.
    if needs_pods then
        local ids = {}
        for _, line in ipairs(vim.fn.readfile(project .. "/project.pbxproj")) do
            local value = line:match('PRODUCT_BUNDLE_IDENTIFIER%s*=%s*"?([%w_.-]+)"?;')
            if value then ids[value] = true end
        end
        if vim.tbl_count(ids) == 1 then id = next(ids) end
    end
    if not id and not needs_pods then id, args, product = settings() end
    local function prepare(changed)
        local lock = dir .. "/Podfile.lock"
        if podfile and (needs_pods or changed or not uv.fs_stat(lock)
            or not vim.deep_equal(vim.fn.readfile(lock), vim.fn.readfile(dir .. "/Pods/Manifest.lock"))) then
            local cmd = { "pod", "install", "--no-repo-update" }
            if uv.fs_stat(dir .. "/../Gemfile.lock") then cmd = vim.list_extend({ "bundle", "exec" }, cmd) end
            build(ctx, "CocoaPods", cmd, dir, env)
            local expected = id
            id, args, product = settings()
            if expected and expected ~= id then error("iOS target changed after pod install", 0) end
            needs_pods = false
            return true
        end
    end
    local function compile()
        build(ctx, "iOS Debug · " .. name, vim.list_extend(args, { "build" }), dir, env)
        local actual = ctx.run({ "plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-", product .. "/Info.plist" })
        if actual ~= id then error("Unexpected iOS bundle ID: " .. actual, 0) end
        return product
    end
    return { id = id, ensure = function()
        if not id then prepare(false) end
        return sync(ctx, id, vim.fs.basename(project) .. "/" .. name, prepare, compile)
    end }
end

-- В проектах с flavors или вычисляемым applicationId спрашиваем сам Android Gradle Plugin.
local function variant(ctx, dir, wrapper, file)
    local source = table.concat(vim.fn.readfile(file), "\n"):gsub("/%*.-%*/", ""):gsub("//[^\n]*", "")
    local id
    for line in source:gmatch("[^\n]+") do
        id = line:match([[^%s*applicationId%s*=?%s*["']([%w_.]+)["']%s*;?%s*$]])
        if id then break end
    end
    if id and not source:find("applicationIdSuffix") and not source:find("productFlavors")
        and not source:find("androidComponents") then
        return { id = id, name = "debug" }
    end
    local init = vim.fn.tempname() .. ".gradle"
    vim.fn.writefile(vim.split([[
gradle.beforeProject { p ->
    if (p.path == ':app') p.pluginManager.withPlugin('com.android.application') {
        def components = p.extensions.getByName('androidComponents')
        components.onVariants(components.selector().withBuildType('debug')) { variant ->
            println("HERMES_VARIANT " + variant.name + " " + variant.applicationId.get())
        }
    }
}
]], "\n"), init)
    local ok, raw = pcall(ctx.run, { wrapper, "-q", "--no-configuration-cache", "--init-script", init, ":app:help" },
        { cwd = dir, timeout = 180000 })
    vim.fn.delete(init)
    if not ok then error(raw, 0) end
    local variants = {}
    for name, app in raw:gmatch("HERMES_VARIANT ([%w_]+) ([%w_.]+)") do
        variants[#variants + 1] = { id = app, name = name, label = name .. " · " .. app }
    end
    return ctx.choose(variants, "Android debug variant")
end

local function android(ctx, dir)
    local wrapper = dir .. "/gradlew"
    local file = files(dir, "app/build.gradle*")[1]
    if not file or not uv.fs_stat(wrapper) then return end
    if vim.fn.executable(wrapper) ~= 1 then error("Gradle wrapper is not executable: " .. wrapper, 0) end
    local v = variant(ctx, dir, wrapper, file)
    local function compile()
        local serial = ctx.device.serial
        local abi = ctx.adb(serial, "shell", "getprop", "ro.product.cpu.abi")
        local task = ":app:assemble" .. v.name:gsub("^%l", string.upper)
        build(ctx, "Android · " .. v.name, { wrapper, task, "-PreactNativeArchitectures=" .. abi,
            "-PreactNativeDevServerPort=" .. ctx.port, "--console=plain" }, dir,
            { ANDROID_SERIAL = serial, RCT_METRO_PORT = ctx.port })
        -- Выбираем только артефакт нужного варианта и архитектуры, не случайный APK.
        local apk
        for _, path in ipairs(files(dir, "app/build/outputs/apk/**/output-metadata.json")) do
            local info = ctx.json(path)
            if info.variantName == v.name and info.applicationId == v.id then
                for _, el in ipairs(info.elements or {}) do
                    local compatible = true
                    for _, filter in ipairs(el.filters or {}) do
                        if filter.filterType ~= "ABI" or filter.value ~= abi then compatible = false end
                    end
                    if compatible and el.outputFile and vim.fs.basename(el.outputFile) == el.outputFile then
                        apk = vim.fs.dirname(path) .. "/" .. el.outputFile
                    end
                end
            end
        end
        if not apk or not uv.fs_stat(apk) then error("No matching debug APK for " .. v.id .. " · " .. abi, 0) end
        return apk
    end
    return { id = v.id, ensure = function() return sync(ctx, v.id, v.name, nil, compile) end }
end

function M.plan(ctx)
    if ctx.device.udid then return ios(ctx, ctx.root .. "/ios") end
    return android(ctx, ctx.root .. "/android")
end

return M
