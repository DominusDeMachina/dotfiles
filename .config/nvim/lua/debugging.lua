-- Адаптеры регистрируем сразу, чтобы работали и встроенные :DapContinue и :DapNew.
-- Тяжёлые модули для интерфейса и Hermes понадобятся только при отладке.
local api = vim.api
local dap = require("dap")
local data = vim.fn.stdpath("data") .. "/debug-adapters/"

-- Вычисляем рабочий каталог при запуске отладки, всегда по текущему файлу.
local function project_dir()
    return vim.fs.root(0, { "package.json", "pyproject.toml", "go.mod", "Cargo.toml", ".git" })
        or vim.fs.dirname(vim.api.nvim_buf_get_name(0))
end

-- Отдельный debugpy запускает файл в терминале с окружением проекта.
dap.adapters.python = { type = "executable", command = vim.fn.expand("~/.local/bin/debugpy-adapter") }
dap.configurations.python = { {
    name = "Python: current file", type = "python", request = "launch",
    program = "${file}", cwd = project_dir, console = "integratedTerminal",
    -- Сначала активное окружение, затем локальные каталоги и системный Python.
    pythonPath = function()
        local root = project_dir()
        for _, dir in ipairs({ vim.env.VIRTUAL_ENV or "", root .. "/.venv", root .. "/venv" }) do
            if dir ~= "" and vim.fn.executable(dir .. "/bin/python") == 1 then return dir .. "/bin/python" end
        end
        return vim.fn.exepath("python3")
    end,
} }

-- Delve слушает только loopback на свободном порту. Доступны пакет и его тесты.
dap.adapters.go = {
    type = "server", host = "127.0.0.1", port = "${port}",
    executable = { command = "dlv", args = { "dap", "--listen=127.0.0.1:${port}" } },
}
dap.configurations.go = {
    { type = "go", request = "launch", name = "Go: package", mode = "debug", program = "${fileDirname}", cwd = project_dir },
    { type = "go", request = "launch", name = "Go: package tests", mode = "test", program = "${fileDirname}", cwd = project_dir },
}

-- Собираем проект через Cargo, а отдельный файл через rustc с отладочными символами.
-- Путь к исполняемому файлу берём из вывода сборки, учитывая target и профиль.
local function rust_program()
    local manifest = vim.fs.find("Cargo.toml", { path = vim.fs.dirname(vim.api.nvim_buf_get_name(0)), upward = true })[1]
    local output = vim.fn.tempname()
    local cmd = manifest and { "cargo", "build", "--bins", "--message-format=json-render-diagnostics", "--manifest-path", manifest }
        or { "rustc", "-g", vim.api.nvim_buf_get_name(0), "-o", output }
    local cwd = manifest and vim.fs.dirname(manifest) or project_dir()
    -- Пока идёт сборка, отдаём управление редактору. DAP дождётся пути или отмены.
    return coroutine.create(function(co)
        -- Возобновляем запуск DAP только после успешной сборки и выбора цели.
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
            -- При закрытии списка без выбора отменяем запуск, не передавая DAP пустой путь.
            vim.ui.select(bins, { prompt = "Rust executable" }, function(bin) coroutine.resume(co, bin or dap.ABORT) end)
        end))
    end)
end

-- Отдельная цель только для исходников Android. launch.json остаётся в общем списке.
dap.adapters.android_jvm = function(done, config)
    require("android_debug").prepare(done, config)
end
dap.providers.configs.android = function(buf)
    local ft = vim.bo[buf].filetype
    if (ft == "java" or ft == "kotlin") and vim.env.NVIM_JAVA_LSP ~= "jdtls" then
        return { require("android_debug").config(buf) }
    end
    return {}
end

-- Системный LLDB через xcrun обслуживает Swift и Rust.
dap.adapters.lldb = { type = "executable", command = "/usr/bin/xcrun", args = { "lldb-dap" } }
-- SwiftPM, отдельные Swift-файлы и приложения Xcode собираются перед запуском LLDB.
dap.adapters.swift_native = function(callback, config)
    require("swift_debug").prepare(callback, config)
end
dap.configurations.swift = { {
    name = "Swift: build and debug", type = "swift_native", request = "launch", program = "${file}",
} }
-- Ручной выбор уже собранного исполняемого файла остаётся отдельной командой.
local swift_executable = {
    type = "lldb", request = "launch", name = "Swift: debug a macOS executable",
    -- В Swift Package Manager запускаем программу из корня пакета.
    cwd = function() return vim.fs.root(0, "Package.swift") or project_dir() end,
    -- Предлагаем каталог сборки и проверяем, что выбран исполняемый файл.
    program = function()
        local root = vim.fs.root(0, "Package.swift")
        local dir = root and (root .. "/.build/debug/") or (project_dir() .. "/")
        local path = vim.fn.input("Swift executable: ", dir, "file")
        if path == "" or path == dir then return dap.ABORT end
        if vim.fn.executable(path) == 1 and vim.fn.isdirectory(path) == 0 then return path end
        vim.notify("Select a built macOS executable", vim.log.levels.WARN)
        return dap.ABORT
    end,
}
api.nvim_create_user_command("DebugSwiftExecutable", function()
    if dap.session() then return vim.notify("Stop the active debug session first", vim.log.levels.WARN) end
    dap.run(swift_executable)
end, { desc = "Debug an existing Swift macOS executable" })
-- Сначала вызываем rust_program, затем передаём его результат LLDB.
dap.configurations.rust = { { type = "lldb", request = "launch", name = "Rust: build and debug",
    program = rust_program, cwd = project_dir } }

-- Один локальный сервер js-debug подходит и для Node.js, и для Chrome.
for _, kind in ipairs({ "pwa-node", "pwa-chrome" }) do
    dap.adapters[kind] = {
        type = "server", host = "127.0.0.1", port = "${port}",
        executable = { command = "node", args = { data .. "js-debug/src/dapDebugServer.js", "${port}", "127.0.0.1" } },
    }
end

-- Для React Native подключаемся к работающему приложению через Metro.
local hermes = { type = "hermes", request = "attach", name = "React Native: attach to Hermes" }
-- Загружаем код поиска устройства только при запросе именно этого адаптера.
dap.adapters.hermes = function(callback, config)
    return require("hermes").adapter(callback, config)
end

-- В проектах React Native добавляем запуск приложения после обычных конфигураций F5.
dap.providers.configs["hermes.launch"] = function(buf)
    return require("hermes_launch").configs(buf)
end

-- Уведомляем один раз после подключения дочерней сессии к выбранному процессу.
dap.listeners.after.event_initialized.hermes = function(session)
    if session.adapter.hermes and session.parent and not session.hermes_connected then
        session.hermes_connected = true
        vim.notify("Hermes attached · " .. session.adapter.hermes)
    end
end

-- В Hermes автоматическое раскрытие переменных вызывает все глобальные геттеры.
-- После шага ссылки устаревают, поэтому раскрываем геттеры только по запросу.
dap.listeners.before.variables.hermes = function(session, err, response)
    if not session.adapter.hermes or err or not response then return end
    for _, variable in ipairs(response.variables or {}) do
        local hint = variable.presentationHint
        if type(hint) == "table" then hint.lazy = nil end
    end
end

-- Адаптеры делят один комплект панелей для текущей сессии.
local panels

-- Окно могли переиспользовать для другого буфера после закрытия панели.
local function visible(view)
    return view and view.win and api.nvim_win_is_valid(view.win) and api.nvim_win_get_buf(view.win) == view.buf
end

-- Запоздалое событие завершения старой сессии не должно закрыть панели новой.
local function close_panels(session)
    if not panels or panels.session ~= session then return end
    local old = panels
    panels = nil
    if old.frames then pcall(old.frames.close) end
    if old.scopes then pcall(old.scopes.close) end
    -- Прячем REPL с сохранением вывода и истории. :DapToggleRepl может сменить окно.
    if old.repl then pcall(dap.repl.close, { mode = "toggle" }) end
end

-- Открываем панели после перехода к исходнику, сохраняя фокус в редакторе.
local function open_panels(session)
    if session.closed or session ~= dap.session() or not session.stopped_thread_id or not session.current_frame then return end
    if panels and panels.session ~= session then close_panels(panels.session) end
    if session.f5_duplicate then
        local win = session.f5_duplicate()
        session.f5_duplicate = nil
        if win and api.nvim_get_current_win() ~= win then pcall(api.nvim_win_hide, win) end
    end
    if not panels then
        panels = { session = session }
        session.on_close.auto_panels = vim.schedule_wrap(close_panels)
    end
    local title = session.adapter.hermes and "Hermes" or session.config.type == "android_jvm" and "Android"
        or session.config.type or "Debug"
    -- Экранируем проценты в названии, поскольку winbar использует формат statusline.
    local function label(win, name)
        vim.wo[win].winbar = " " .. title:gsub("%%", "%%%%") .. "  /  " .. name
    end
    -- Восстанавливаем только закрытые панели, пока сессия остаётся активной.
    local function sidebar(key, name, command)
        if visible(panels[key]) then return end
        local widgets = require("dap.ui.widgets")
        local view = widgets.sidebar(widgets[key], { wrap = false }, command)
        panels[key] = view
        local buf, win = view.open()
        -- Для Frames нужен delete, иначе выбор кадра закрывает саму панель.
        vim.bo[buf].bufhidden = key == "frames" and "delete" or "wipe"
        vim.wo[win].winfixbuf = true
        label(win, name)
    end
    -- На широком экране панели справа, на узком делим нижнюю область.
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
        -- Делим окно Scopes, чтобы не менять размер редактора вторично.
        api.nvim_win_call(panels.scopes.win, function()
            sidebar("frames", "Frames", wide and "belowright split" or "rightbelow vsplit")
        end)
    end
end

-- Отдельные запросы переменных нужны только Android-адаптеру.
dap.listeners.before.scopes.android = function(session, err, response, request)
    if session.config.type ~= "android_jvm" or err or not response or not session.current_frame
        or session.current_frame.id ~= request.frameId then return end
    for _, scope in ipairs(response.scopes) do
        if scope.presentationHint == "locals" then
            require("android_debug").locals(session, scope, function()
                if panels and panels.session == session and visible(panels.scopes) then panels.scopes.refresh() end
            end)
        end
    end
end

-- Отбрасываем запоздалые ответы от уже покинутых кадров.
dap.listeners.after.scopes.auto_panels = function(session, _, _, request)
    if request and session.current_frame and session.current_frame.id == request.frameId then
        -- Даём nvim-dap завершить текущую обработку события перед созданием окон.
        vim.schedule(function() open_panels(session) end)
    end
end

-- Учитываем и подтверждение команды, и событие продолжения работы.
-- У некоторых адаптеров после continue приходит только подтверждение.
local function on_resume(session)
    if not panels or panels.session ~= session then return end
    if panels.closing then return end
    local current = panels
    current.closing = true
    -- Через 200 мс проверяем, не успела ли отладка остановиться на следующей строке.
    vim.defer_fn(function()
        current.closing = nil
        if panels == current and not session.stopped_thread_id then close_panels(session) end
    end, 200)
end
-- Шаги и продолжение временно скрывают панели, завершение закрывает их сразу.
for _, event in ipairs({ "event_continued", "continue", "next", "stepIn", "stepOut" }) do
    dap.listeners.after[event].auto_panels = on_resume
end
dap.listeners.after.event_exited.auto_panels = close_panels
dap.listeners.after.event_terminated.auto_panels = close_panels

-- В Hermes точка останова ставит единственный поток JS на паузу.
-- Флаг allThreadsStopped позволяет nvim-dap перейти к исходнику и запросить переменные.
dap.listeners.before.event_stopped.hermes = function(session, event)
    if session.adapter.hermes and event.reason == "pause" and event.threadId ~= nil then
        event.allThreadsStopped = true
    end
end

-- Chrome открывает локальное приложение с корнем исходников в каталоге проекта.
local browser = {
    type = "pwa-chrome", request = "launch", name = "Chrome: development server", webRoot = project_dir,
    -- Запрашиваем адрес при каждом запуске, так как порт сервера может измениться.
    url = function() return vim.fn.input("URL: ", "http://localhost:5173") end,
}
-- Для TypeScript и JSX добавляем загрузчик tsx. Везде доступны Chrome и Hermes.
for _, ft in ipairs({ "javascript", "javascriptreact", "typescript", "typescriptreact" }) do
    local node = {
        type = "pwa-node", request = "launch", name = "Node: current file",
        program = "${file}", cwd = project_dir, sourceMaps = true, console = "internalConsole",
    }
    if ft ~= "javascript" then node.runtimeArgs = { "--import", data .. "tsx/node_modules/tsx/dist/loader.mjs" } end
    dap.configurations[ft] = { node, browser, hermes }
end
-- HTML открываем как локальный файл или через сервер. Для CSS нужен сервер.
dap.configurations.html = { {
    type = "pwa-chrome", request = "launch", name = "Chrome: current HTML file",
    file = "${file}", webRoot = "${fileDirname}",
}, browser }
dap.configurations.css = { browser }

-- Bash из Homebrew поддерживает bashdb. Системные утилиты указаны явно.
local bash = data .. "bash/extension/"
dap.adapters.bashdb = { type = "executable", command = "node", args = { bash .. "out/bashDebug.js" } }
dap.configurations.sh = { {
    type = "bashdb", request = "launch", name = "Bash: current script", program = "${file}", cwd = "${fileDirname}",
    pathBash = "/opt/homebrew/bin/bash", pathBashdb = bash .. "bashdb_dir/bashdb",
    pathBashdbLib = bash .. "bashdb_dir", pathCat = "/bin/cat", pathMkfifo = "/usr/bin/mkfifo",
    pathPkill = "/usr/bin/pkill", terminalKind = "debugConsole", env = vim.empty_dict(), args = {},
} }
dap.configurations.bash = dap.configurations.sh

-- Два режима Lua — отдельный процесс LuaJIT или подключение ко второму Neovim.
local lua_dir = data .. "lua/extension"
dap.adapters["lua-local"] = { type = "executable", command = "node", args = { lua_dir .. "/extension/debugAdapter.js" } }
dap.adapters.nlua = { type = "server", host = "127.0.0.1", port = 8086 }
dap.configurations.lua = {
    { type = "lua-local", request = "launch", name = "LuaJIT: current file", extensionPath = lua_dir,
        program = { lua = vim.fn.exepath("luajit"), file = "${file}" }, cwd = "${fileDirname}" },
    { type = "nlua", request = "attach", name = "Neovim Lua: attach to :DebugLuaServer" },
}
-- Запускаем сервер только явной командой и только для локального подключения.
api.nvim_create_user_command("DebugLuaServer", function()
    require("osv").launch({ host = "127.0.0.1", port = 8086 })
end, { desc = "Allow the other Neovim instance to debug this one" })

-- Все клавиши отладки работают в Normal mode и имеют подсказки для поиска.
local function map(key, action, desc) vim.keymap.set("n", key, action, { desc = desc }) end
-- F5 запускает или продолжает отладку, F9 управляет точками останова, F10/F11 делают шаги.
map("<F5>", function()
    -- Активная сессия всегда получает Continue, даже после перехода в другой буфер.
    if dap.session() then return dap.continue() end
    local ft = vim.bo.filetype
    local jvm = (ft == "java" or ft == "kotlin") and vim.env.NVIM_JAVA_LSP ~= "jdtls"
    if (jvm or ft == "swift") and vim.bo.modified then
        return vim.notify("Save the file before debugging", vim.log.levels.WARN)
    end
    if jvm and not require("android_debug").config(0) then return require("jvm_debug").start() end
    dap.continue()
end, "Start or continue debugging")
map("<F9>", dap.toggle_breakpoint, "Toggle breakpoint")
map("<F10>", dap.step_over, "Step over")
map("<F11>", dap.step_into, "Step into")
map("<S-F11>", dap.step_out, "Step out")
-- От Hermes только отсоединяемся, чтобы приложение на устройстве продолжало работать.
map("<S-F5>", function()
    local session = dap.session()
    if not session and package.loaded.android_debug and require("android_debug").cancel() then return end
    if session and session.adapter.hermes then return dap.disconnect({ terminateDebuggee = false }) end
    dap.terminate()
end, "Stop debugging")
-- В Herdr Shift-F5 и Shift-F11 иногда приходят как F17 и F23.
if vim.env.HERDR_ENV == "1" then
    vim.keymap.set("n", "<F17>", "<S-F5>", { remap = true, desc = "Stop debugging (Herdr)" })
    vim.keymap.set("n", "<F23>", "<S-F11>", { remap = true, desc = "Step out (Herdr)" })
end
-- Показываем значение под курсором, подгружая виджеты только при необходимости.
map("<F8>", function() require("dap.ui.widgets").hover() end, "Inspect value under cursor")

-- Панели с переменными и стеком можно открыть отдельно от автоматической раскладки.
for name, key in pairs({ DebugScopes = "scopes", DebugFrames = "frames" }) do
    -- Выбираем нужное содержимое и показываем его в центре экрана.
    api.nvim_create_user_command(name, function()
        local widgets = require("dap.ui.widgets")
        widgets.centered_float(widgets[key])
    end, {})
end

-- Открываем React Native DevTools для локального Metro с необязательным портом.
api.nvim_create_user_command("Hermes", function(opts)
    require("hermes").devtools(opts.args)
end, { nargs = "?", desc = "Open React Native DevTools via local Metro [port]" })

-- Прямое подключение из редактора не должно прерывать другую отладочную сессию.
api.nvim_create_user_command("HermesAttach", function(opts)
    if dap.session() then
        vim.notify("Stop the active debug session first", vim.log.levels.WARN)
        return
    end
    dap.run(vim.tbl_extend("force", hermes, { port = opts.args }))
end, { nargs = "?", desc = "Attach nvim-dap to Hermes via local Metro [port]" })
