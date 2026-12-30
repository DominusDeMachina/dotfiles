-- IntelliJ сам собирает Maven/Gradle-модуль перед запуском JVM через nvim-dap.
-- Имя класса из CodeLens учитывает package, top-level main и @file:JvmName.
local M = {}
local api = vim.api
local pending

local function choose(items, prompt, done)
    if #items == 1 then return done(items[1]) end
    vim.ui.select(items, { prompt = prompt }, function(item) if item then done(item) end end)
end

local function launch_main(name, uri, client)
    -- IntelliJ opens its own locals/stack view on stop. Only hide that duplicate
    -- on F5, and leave an already open panel (including watches) alone.
    local dap = require("dap")
    local function existing()
        for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_buf_get_name(api.nvim_win_get_buf(w)) == "intellij-lsp://debug" then return w end
        end
    end
    dap.listeners.on_session.jvm_f5 = function(_, session)
        if not session then return end
        dap.listeners.on_session.jvm_f5 = nil
        if session.config.type ~= "intellij_jvm" or session.config.mainClass ~= name then return end
        dap.listeners.before.event_stopped.jvm_f5 = function(stopped)
            if stopped ~= session or existing() then return end
            session.f5_duplicate = existing
        end
        session.on_close.jvm_f5 = function() dap.listeners.before.event_stopped.jvm_f5 = nil end
    end
    require("intellij-lsp.run").launch(name, uri, false, { client = client })
end

local function start()
    local buf = api.nvim_get_current_buf()
    local file = api.nvim_buf_get_name(buf)
    local token = {}
    pending = token
    local function active()
        return pending == token and api.nvim_get_current_buf() == buf and api.nvim_buf_get_name(buf) == file
            and not vim.bo[buf].modified and not require("dap").session()
    end
    local function warn(message)
        if active() then vim.notify("JVM: " .. message, vim.log.levels.WARN) end
    end

    local ij = require("intellij-lsp.client")
    local progress = require("intellij-lsp.progress")
    local client
    local function resolve(path)
        if not active() then return end
        local uri = vim.uri.from_fname(path)
        local sent = ij.request_lenses(client, buf, function(err, lenses)
            if not active() then return end
            if err then return warn(err.message or "CodeLens request failed") end
            local mains, tests = {}, false
            for _, lens in ipairs(lenses or {}) do
                local cmd = lens.command
                if cmd and cmd.command == "intellij.jvm.runMain" then
                    local name = vim.tbl_get(cmd, "arguments", 1, "mainClass")
                    if name and not vim.tbl_contains(mains, name) then table.insert(mains, name) end
                elseif cmd and cmd.command == "intellij.jvm.runTest" then
                    tests = true
                end
            end
            if #mains > 0 then
                return choose(mains, "JVM main class", function(name)
                    if active() then launch_main(name, uri, client) end
                end)
            end
            if tests and path == file then return require("intellij-lsp.test").run_at_cursor(false) end

            -- Для вспомогательного файла ищем точки входа в том же модуле.
            -- rg только отбирает файлы, класс всегда определяет IntelliJ.
            local root = vim.fs.root(buf, { "pom.xml", "build.gradle", "build.gradle.kts" })
            if path ~= file or not root or vim.fn.executable("rg") ~= 1 or not vim.uv.fs_stat(root .. "/src/main") then
                return warn("No JVM main or test found. Open the entry point.")
            end
            vim.system({ "rg", "--no-config", "-l", "-U", "-g", "*.java", "-g", "*.kt",
                [[\b(?:void|fun)\s+main\s*\(]], "src/main" }, { cwd = root, text = true }, vim.schedule_wrap(function(r)
                if not active() then return end
                local paths = vim.tbl_filter(function(p) return root .. "/" .. p ~= file end,
                    vim.split(r.stdout or "", "\n", { trimempty = true }))
                if #paths == 0 then return warn("No JVM main or test found. Open the entry point.") end
                choose(vim.fn.sort(paths), "JVM entry point", function(p) resolve(root .. "/" .. p) end)
            end))
        end, { textDocument = { uri = uri } })
        if not sent then warn("IntelliJ LSP is not available") end
    end

    -- F5 можно нажать сразу после открытия проекта, до завершения импорта.
    local started = vim.uv.hrtime()
    local function wait_for_import()
        if not active() then return end
        client = vim.lsp.get_clients({ bufnr = buf, name = ij.NAME })[1]
        local state = client and progress.import_state(client.id)
        if state and (state.phase == "FAILED" or state.phase == "CANCELLED") then
            return warn("Import failed. See :IntellijLspOutput")
        end
        if client and progress.is_ready(client.id) then return resolve(file) end
        if vim.uv.hrtime() - started > 180e9 then return warn("Import timed out. See :IntellijLspOutput") end
        vim.defer_fn(wait_for_import, 250)
    end
    wait_for_import()
    if not client or not progress.is_ready(client.id) then vim.notify("Waiting for IntelliJ project import…") end
end

-- Keep any extra launch.json configurations reachable from the same key.
function M.start()
    local dap = require("dap")
    local buf = api.nvim_get_current_buf()
    local items = { { name = "JVM: build and debug" } }
    vim.list_extend(items, dap.providers.configs["dap.global"](buf))
    vim.list_extend(items, dap.providers.configs["dap.launch.json"](buf))
    if #items == 1 then return start() end
    vim.ui.select(items, { prompt = "Configuration", format_item = function(v) return v.name end }, function(item)
        if not item or api.nvim_get_current_buf() ~= buf or dap.session() then return end
        if item == items[1] then start() else dap.run(item) end
    end)
end

return M
