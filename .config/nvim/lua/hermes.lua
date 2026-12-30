-- Ищем Hermes в локальном Metro через те же адреса, что и Expo CLI.
local M = {}
local api = vim.api

-- Единый префикс помогает отличить сообщения Metro от ошибок других отладчиков.
local function warn(message)
    vim.notify("Hermes: " .. message, vim.log.levels.WARN)
end

-- Запросы к локальному Metro идут без прокси и настроек curl. Ограничиваем ответ 1 МиБ.
local function request(url, method, callback)
    vim.system({
        "/usr/bin/curl", "-q", "--noproxy", "*", "-sS", "-i", "--max-filesize", "1048576",
        -- Запуск DevTools может занять больше времени, чем чтение списка приложений.
        "--max-time", method == "POST" and "5" or "2",
        "--request", method, url,
    }, { text = true }, vim.schedule_wrap(function(result)
        -- В основном цикле Neovim проверяем завершение curl и статус HTTP.
        if result.code == 28 and method == "POST" then
            return warn("Metro did not confirm the launch. Check React Native DevTools.")
        end
        if result.code ~= 0 then return warn("Cannot reach " .. url .. ". Check the local Metro port.") end
        local headers, body = result.stdout:match("^(.-)\n\n(.*)$")
        local status = headers and headers:match("^HTTP/%S+ (%d+)")
        if status ~= "200" then
            return warn("Metro returned HTTP " .. (status or "?") .. ". Check the app and Metro output.")
        end
        callback(body, headers)
    end))
end

-- Из списка целей выбираем приложения React Native с поддержкой перезагрузки.
local function targets(body)
    local ok, pages = pcall(vim.json.decode, body)
    if not ok or not vim.islist(pages) then return end
    -- Отбрасываем служебный контекст Reanimated и записи без идентификатора.
    return vim.tbl_filter(function(page)
        if type(page) ~= "table" or type(page.id) ~= "string" or page.id == "" then return false end
        if page.description == "Reanimated UI runtime [C++ connection]" then return false end
        return vim.tbl_get(page, "reactNative", "capabilities", "nativePageReloads") == true
            or page.title == "React Native Experimental (Improved Chrome Reloads)"
    end, pages)
end

-- Различаем приложения на нескольких устройствах по имени, пакету и ID.
local function label(page)
    return ("%s  ·  %s  ·  %s"):format(page.deviceName or "Device", page.appId or page.title or "App", page.id)
end

-- Порт задаётся в команде, через RCT_METRO_PORT или стандартным значением 8081.
local function pick(arg, callback, launch)
    local port = tostring(arg ~= "" and arg or vim.env.RCT_METRO_PORT or "8081")
    if not port:match("^%d+$") or tonumber(port) < 1 or tonumber(port) > 65535 then
        return warn("Expected a port from 1 to 65535.")
    end
    if launch then return require("hermes_launch").start(launch, tostring(tonumber(port)), targets, callback) end
    local base = "http://127.0.0.1:" .. tonumber(port)
    local file = vim.api.nvim_buf_get_name(0)
    -- До запроса целей проверяем сервер и извлекаем корень проекта из заголовка.
    request(base .. "/status", "GET", function(body, headers)
        if vim.trim(body) ~= "packager-status:running" then return warn("No Metro server at " .. base) end
        local _, last = headers:lower():find("\nx-react-native-project-root:", 1, true)
        local project = last and headers:match("[ \t]*([^\n]+)", last + 1)
        ---@type string?
        local root = project and vim.uri.decode(project)
        if root and not vim.startswith(root, "/") then root = nil end
        -- Автовыбор допустим только для единственного приложения из проекта текущего файла.
        request(base .. "/json/list", "GET", function(json)
            local apps = targets(json)
            if not apps then return warn("Invalid Metro target list.") end
            if #apps == 0 then return warn("Open a Hermes development build or Expo Go on Metro port " .. port) end
            -- Отмена выбора оставляет отладчик в прежнем состоянии.
            local function launch(page)
                if page then callback(page, base, root) end
            end
            if #apps == 1 and root and vim.startswith(file, root .. "/") then return launch(apps[1]) end
            vim.ui.select(apps, {
                prompt = "Hermes · Metro " .. port .. (root and " · " .. root or ""),
                format_item = label,
            }, launch)
        end)
    end)
end

-- Открываем React Native DevTools для выбранной цели через локальный Metro.
function M.devtools(port)
    pick(port, function(page, base)
        -- Показываем имя приложения только после подтверждения запуска.
        request(base .. "/open-debugger?target=" .. vim.uri.encode(page.id, "rfc2396"), "POST", function()
            vim.notify("React Native DevTools: " .. label(page))
        end)
    end)
end

-- Для подключения DAP запускаем локальный мост. Панели инспектора до этого не нужны.
local function bridge(url, name, ready)
    local script = vim.fn.stdpath("data") .. "/debug-adapters/hermes/bridge.cjs"
    if vim.fn.executable("node") ~= 1 then return warn("Node.js is missing from PATH.") end
    if vim.fn.filereadable(script) ~= 1 then return warn("Missing " .. script) end
    local inspector = require("hermes_inspector")
    -- Первая строка содержит адрес WebSocket. Дальше идут записи инспектора в формате JSON Lines.
    local proc, connected
    local fragments = {}
    proc = vim.system({ "node", script, url }, {
        stdin = true, text = true,
        -- Разрыв чтения из stdout может попасть внутрь записи. Хвост дожидается следующей порции.
        stdout = function(_, chunk)
            if not chunk then return end
            -- Склеиваем части длинного ответа единожды, когда получен перевод строки.
            local lines, start = {}, 1
            while true do
                local stop = chunk:find("\n", start, true)
                if not stop then break end
                fragments[#fragments + 1] = chunk:sub(start, stop - 1)
                lines[#lines + 1] = table.concat(fragments)
                fragments, start = {}, stop + 1
            end
            if start <= #chunk then fragments[#fragments + 1] = chunk:sub(start) end
            if #lines == 0 then return end
            -- Применяем готовые записи по порядку в основном цикле редактора.
            vim.schedule(function()
                for _, line in ipairs(lines) do
                    if not connected then
                        if not line:match("^ws://127%.0%.0%.1:%d+/[%x%-]+$") then
                            proc:kill(15)
                            return warn("Invalid debugger address")
                        end
                        connected = true
                        inspector.start(proc, name)
                        ready(line)
                    else
                        local ok, item = pcall(vim.json.decode, line)
                        if ok and type(item) == "table" then inspector.receive(proc, item) end
                    end
                end
            end)
        end,
    }, vim.schedule_wrap(function(result)
        -- Останавливаем именно завершившееся подключение, даже если успели открыть новое.
        inspector.stop(proc)
        if result.code ~= 0 or not connected then
            local message = vim.trim(result.stderr or "")
            warn(message ~= "" and message or "Metro closed the inspector connection.")
        end
    end))
end

-- Адаптер nvim-dap получает параметры подключения после выбора приложения в Metro.
function M.adapter(callback, config)
    local launch = config.hermesLaunch
    config.hermesLaunch = nil
    local fallback = vim.fs.root(0, "package.json") or vim.fn.getcwd()
    -- Принимаем WebSocket только от того же локального сервера.
    pick(config.port or "", function(page, base, root)
        local ws = page.webSocketDebuggerUrl
        if type(ws) ~= "string" or not vim.startswith(ws, "ws://" .. base:sub(8) .. "/inspector/debug?") then
            return warn("Invalid local inspector URL")
        end
        root = root or fallback
        local name = label(page)
        -- Настраиваем копию pwa-node, чтобы обычная отладка Node.js сохранила свои параметры.
        bridge(ws, name, function(address)
            local adapter = vim.deepcopy(require("dap").adapters["pwa-node"])
            adapter.hermes = name
            -- Мост уже выбрал порт. Явно указываем корни исходников и адрес сеанса.
            config.port = nil
            config.type = "pwa-node"
            config.cwd, config.localRoot, config.remoteRoot = root, root, base
            config.websocketAddress = address
            -- Ждём карты исходников перед продолжением. На подключение отводим 5 секунд.
            config.sourceMaps, config.pauseForSourceMap = true, true
            config.autoAttachChildProcesses, config.attachExistingChildren = false, false
            config.restart, config.timeout = false, 5000
            -- Metro отдаёт код по сети. Исключаем внутренние модули из поиска локальных файлов.
            config.outFiles = {}
            config.sourceMapPathOverrides = {
                ["/[metro-project]/*"] = root .. "/*",
                [base .. "/[metro-project]/*"] = root .. "/*",
            }
            config.resolveSourceMapLocations = { "!**/__prelude__/**", "!webpack:**", "!**/node_modules/react-devtools-core/**" }
            callback(adapter)
        end)
    end, launch)
end

-- Объявляем команды сразу, а код отрисовки и обработчики окна загружаем по требованию.
for _, title in ipairs({ "Network", "Redux", "Zustand", "Components" }) do
    api.nvim_create_user_command("Hermes" .. title, function()
        require("hermes_inspector").show(title:lower())
    end, { desc = "View Hermes " .. title })
end

-- Обе команды управляют одним фильтром. Пустая строка сбрасывает фильтр активной вкладки.
for _, name in ipairs({ "HermesFilter", "HermesSearch" }) do
    api.nvim_create_user_command(name, function(opts)
        require("hermes_inspector").search(opts.args)
    end, { nargs = "*", desc = "Filter the current Hermes tab or reset with no arguments" })
end

-- Удаляем историю вместе с кэшем тел запросов.
api.nvim_create_user_command("HermesClear", function()
    require("hermes_inspector").clear()
end, { desc = "Clear all Hermes event history" })

-- Открываем копию шаблона интеграции в отдельной вкладке без записи в проект.
api.nvim_create_user_command("HermesHelper", function(opts)
    local name = ({ redux = "hermesRedux.ts", zustand = "hermesZustand.ts" })[opts.args]
    if not name then return vim.notify("Use :HermesHelper redux or :HermesHelper zustand") end
    local path = vim.fn.stdpath("data") .. "/debug-adapters/hermes/" .. name
    local lines = vim.fn.readfile(path)
    vim.cmd.tabnew()
    api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.bo.filetype, vim.bo.modified = "typescript", false
    vim.notify("Use :write path/to/" .. name .. " to save a copy into your app")
end, {
    nargs = 1,
    -- Для Tab предлагаем только поддерживаемые хранилища состояния.
    complete = function() return { "redux", "zustand" } end,
})

return M
