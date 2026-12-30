-- Сверяем сохранённые исходники Maven с javac, включая файлы, ещё не открытые в редакторе.
local M = {}
local api, diagnostic = vim.api, vim.diagnostic
local ns = api.nvim_create_namespace("java-project-javac")
local projects = {}

-- Обновляем только изменившиеся файлы. На одной строке ошибка LSP важнее копии от javac.
local function refresh_buffer(root, state, buf)
    local file = api.nvim_buf_is_valid(buf) and api.nvim_buf_get_name(buf)
    if not file or not vim.startswith(file, root .. "/") then
        if file and state.visible[buf] then diagnostic.reset(ns, buf) end
        state.visible[buf], state.buffers[buf], state.errors[buf] = nil, nil, nil
        return
    end

    local errors, covered, visible = {}, {}, {}
    for _, d in ipairs(diagnostic.get(buf, { severity = diagnostic.severity.ERROR })) do
        if d.namespace ~= ns then
            covered[d.lnum] = true
            table.insert(errors, d)
        end
    end
    for _, d in ipairs(state.buffers[buf] or {}) do
        if not covered[d.lnum] then
            table.insert(visible, d)
            table.insert(errors, d)
        end
    end

    -- diagnostic.set дополняет входные таблицы полями Neovim. Кэш сравниваем с исходной версией.
    if #visible == 0 then
        if state.visible[buf] then diagnostic.reset(ns, buf) end
        state.visible[buf] = nil
    elseif not vim.deep_equal(state.visible[buf], visible) then
        state.visible[buf] = visible
        diagnostic.set(ns, buf, vim.deepcopy(visible))
    end
    state.errors[buf] = #errors > 0 and { file = file, items = errors } or nil
end

-- Для строки состояния нужны только число ошибок и первое место по имени файла и строке.
-- Полный список формируется при вызове <leader>je, без сортировки на каждое событие LSP.
local function refresh(root, state)
    state.publishing = true
    for buf in pairs(state.changed) do refresh_buffer(root, state, buf) end
    state.changed, state.publishing = {}, false

    local first, count = nil, 0
    for _, entry in pairs(state.errors) do
        count = count + #entry.items
        if not first or entry.file < first.file then first = entry end
    end
    state.label = ""
    if first then
        local line = first.items[1].lnum
        for _, item in ipairs(first.items) do line = math.min(line, item.lnum) end
        state.label = (" Project E:%d  %s:%d "):format(count, vim.fs.basename(first.file), line + 1)
    end
    vim.cmd.redrawstatus()
end

-- Переводим координаты javac в формат Neovim. Предыдущие ошибки тоже пересматриваем,
-- чтобы после исправления убрать их из буфера и счётчика.
local function publish(root, state, items)
    local by_buf = {}
    for _, item in ipairs(items) do
        if item.valid == 1 and item.type == "E" and item.bufnr > 0 then
            local buf = item.bufnr
            by_buf[buf] = by_buf[buf] or {}
            table.insert(by_buf[buf], {
                bufnr = buf, lnum = item.lnum - 1, col = math.max(0, item.col - 1),
                message = item.text, severity = diagnostic.severity.ERROR, source = "javac",
            })
            state.changed[buf] = true
        end
    end
    for buf in pairs(state.buffers) do state.changed[buf] = true end
    state.buffers = by_buf
    refresh(root, state)
end

-- При отсутствии mvn, JDK или рабочего каталога vim.system может упасть до запуска.
-- Возвращаем такую ошибку в обычный обработчик, чтобы проверка не зависла в состоянии busy.
local function run(cmd, opts, callback)
    local ok, err = pcall(vim.system, cmd, opts, vim.schedule_wrap(callback))
    if not ok then callback({ code = -1, stdout = "", stderr = tostring(err) }) end
end

-- Для каждого модуля выполняется не больше одной проверки одновременно.
local function check(root, state, jdk)
    local revision = state.revision
    state.busy = true

    -- Если во время проверки файлы сохранили ещё раз, старый результат уже не нужен.
    local function finish(items, failure)
        state.busy = false
        if revision ~= state.revision then return check(root, state, jdk) end
        state.failed = failure ~= nil
        publish(root, state, items)
        if failure then
            vim.notify("Java check (" .. vim.fs.basename(root) .. ") failed\n" .. failure, vim.log.levels.WARN)
        end
    end

    -- Проверяем код вместе с тестами. Выключаем обработчики аннотаций и не трогаем target/.
    local function compile()
        local files = vim.fn.globpath(root, "src/{main,test}/java/**/*.java", false, true)
        if #files == 0 then return finish({}) end
        local output = vim.fn.tempname()
        local cmd = { jdk .. "/bin/javac", "-J-Duser.language=en", "-proc:none", "-encoding", "UTF-8",
            "-Xmaxerrs", "1000", "-d", output, "-classpath", state.classpath }
        if state.release then vim.list_extend(cmd, { "--release", state.release }) end
        vim.list_extend(cmd, files)
        -- Удаляем временные .class даже при ошибке компиляции или смене ревизии.
        run(cmd, { cwd = root, text = true, timeout = 60000 }, function(result)
            vim.fn.delete(output, "rf")
            if revision ~= state.revision or result.code == 0 then return finish({}) end
            -- Разбираем позицию указателя ^, сохраняя пользовательский quickfix без изменений.
            local stderr = result.stderr or ""
            local items = vim.fn.getqflist({
                lines = vim.split(stderr, "\n"),
                efm = "%E%f:%l: error: %m,%W%f:%l: warning: %m,%-Z%p^,%-C%.%#,%-G%.%#",
            }).items or {}
            for _, item in ipairs(items) do
                if item.type == "E" and item.valid == 1 then return finish(items) end
            end
            finish({}, vim.trim(stderr):sub(1, 350))
        end)
    end

    -- Переиспользуем classpath и целевую версию Java до изменения pom.xml или :JavaCheck.
    if state.classpath then return compile() end
    local ok, pom = pcall(vim.fn.readfile, root .. "/pom.xml")
    if not ok then return finish({}, tostring(pom)) end
    state.release = table.concat(pom, "\n"):match("<maven%.compiler%.release>%s*(%d+)%s*<")
    local path = vim.fn.tempname()
    local dependencies = state.dependencies
    -- Сохранение .java во время работы Maven оставляет вычисленный classpath пригодным.
    -- Если изменился сам pom.xml, запрашиваем зависимости заново.
    run({ "mvn", "-B", "-q", "-ntp", "dependency:build-classpath", "-DincludeScope=test",
        "-Dmdep.outputFile=" .. path }, { cwd = root, env = { JAVA_HOME = jdk }, text = true, timeout = 90000 },
        function(result)
            local deps = vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or {}
            vim.fn.delete(path)
            if dependencies ~= state.dependencies then return finish({}) end
            if result.code ~= 0 then
                return finish({}, vim.trim((result.stdout or "") .. (result.stderr or "")):sub(1, 350))
            end
            state.classpath = deps[1] or ""
            if revision ~= state.revision then return finish({}) end
            compile()
        end)
end

-- При перерисовке статусной строки читаем только готовые значения из памяти.
function M.status()
    local state = projects[vim.b.java_check_root or ""]
    if not state then return "" end
    if state.busy then return " Java checking… " end
    if state.failed then return " Java check failed " end
    return state.label or ""
end

-- Регистрируем фоновые проверки, ручной запуск и отображение ошибок.
function M.setup(jdk)
    local group = api.nvim_create_augroup("JavaProjectDiagnostics", { clear = true })
    local generation = 0

    -- Проверяем модуль при первом открытии. Повторный запуск нужен при записи или по команде.
    local function request(buf, force, refresh_dependencies)
        local root = vim.fs.root(buf, "pom.xml")
        vim.b[buf].java_check_generation = generation
        vim.b[buf].java_check_root = nil
        if not root then return end
        if not force and not projects[root] and vim.fn.isdirectory(root .. "/src/main/java") == 0
            and vim.fn.isdirectory(root .. "/src/test/java") == 0 then return end
        vim.b[buf].java_check_root = root
        local state = projects[root]
        if state and not force then return true end
        if not state then
            state = { buffers = {}, visible = {}, errors = {}, changed = {}, revision = 0, dependencies = 0 }
            projects[root] = state
            -- Уже открытые файлы могли получить диагностику до регистрации проекта.
            for _, existing in ipairs(api.nvim_list_bufs()) do
                if vim.startswith(api.nvim_buf_get_name(existing), root .. "/") then
                    state.changed[existing] = true
                end
            end
        end
        if refresh_dependencies then
            state.dependencies = state.dependencies + 1
            state.classpath = nil
        end
        state.revision = state.revision + 1
        if state.busy then return true end
        if state.timer and not state.timer:is_closing() then state.timer:close() end
        local revision = state.revision
        -- Серия сохранений подряд запускает одну проверку после паузы в 450 мс.
        state.timer = vim.defer_fn(function()
            if revision ~= state.revision then return end
            state.timer = nil
            check(root, state, jdk)
            vim.cmd.redrawstatus()
        end, 450)
        return true
    end

    -- Запоминаем и отсутствие Maven в буфере, чтобы не обходить дерево при каждом переключении.
    -- При смене каталога, возвращении в редактор или изменении pom.xml ищем корни заново.
    api.nvim_create_autocmd({ "DirChanged", "FocusGained" }, {
        group = group, callback = function() generation = generation + 1 end,
    })
    api.nvim_create_autocmd({ "BufEnter", "BufFilePost" }, {
        group = group,
        -- После переименования буфер может принадлежать уже другому проекту.
        callback = function(ev)
            if vim.bo[ev.buf].buftype == "" and (ev.event == "BufFilePost"
                or vim.b[ev.buf].java_check_generation ~= generation) then
                request(ev.buf, false, false)
            end
        end,
    })
    api.nvim_create_autocmd("BufWritePost", {
        group = group, pattern = { "*.java", "pom.xml" },
        -- Для обычных изменений Java повторная загрузка зависимостей не требуется.
        callback = function(ev)
            local pom = vim.fs.basename(ev.file) == "pom.xml"
            if pom then generation = generation + 1 end
            request(ev.buf, true, pom)
        end,
    })
    -- Принудительно перечитываем pom.xml, включая изменения за пределами Neovim.
    api.nvim_create_user_command("JavaCheck", function()
        if not request(api.nvim_get_current_buf(), true, true) then
            vim.notify("No pom.xml found", vim.log.levels.WARN)
        end
    end, { desc = "Refresh dependencies and check all saved Maven Java sources" })

    -- Ошибки проекта открываются в локальном списке окна, оставляя quickfix нетронутым.
    vim.keymap.set("n", "<leader>je", function()
        local state = projects[vim.b.java_check_root or ""]
        if not state then return vim.notify("Open a Maven project first") end
        if not next(state.errors) then
            return vim.notify(state.failed and "Java check failed" or
                (state.busy or not state.label) and "Checking Java sources…" or "No project errors")
        end
        local errors = {}
        for _, entry in pairs(state.errors) do vim.list_extend(errors, entry.items) end
        vim.fn.setloclist(0, {}, " ", { title = "Project errors", items = diagnostic.toqflist(errors) })
        vim.cmd.lopen()
    end, { desc = "Show Java project errors" })

    api.nvim_create_autocmd({ "DiagnosticChanged", "BufWipeout", "BufFilePost" }, {
        group = group,
        -- Несколько событий за один проход редактора обновят каждый буфер только один раз.
        callback = function(ev)
            if not next(projects) then return end
            local file = api.nvim_buf_get_name(ev.buf)
            for root, state in pairs(projects) do
                if not state.publishing and (state.errors[ev.buf] or state.buffers[ev.buf]
                    or vim.startswith(file, root .. "/")) then
                    state.changed[ev.buf] = true
                    if not state.pending then
                        state.pending = true
                        -- Выполняем слияние вне обработчика LSP, игнорируя собственные публикации.
                        vim.schedule(function()
                            state.pending = false
                            if next(state.changed) then refresh(root, state) end
                        end)
                    end
                end
            end
        end,
    })

    -- Добавляем индикатор перед разделителем statusline только один раз.
    local indicator = [[%#DiagnosticError#%{v:lua.require('java_diagnostics').status()}%*]]
    if not vim.o.statusline:find(indicator, 1, true) then
        -- Функция подстановки сохраняет буквальные символы % в формате индикатора.
        vim.o.statusline = vim.o.statusline:gsub("%%=", function() return indicator .. "%=" end, 1)
    end
end

return M
