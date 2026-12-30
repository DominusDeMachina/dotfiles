-- Системная Java запускает серверы. Для анализа кода и javac предпочитаем JDK 21 из Gradle.
local api = vim.api
local home = "/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home"
local java = home .. "/bin/java"
local jdk21 = vim.fn.glob("~/.gradle/jdks/*/jdk-21*/Contents/Home", false, true)[1]

-- У многомодульной сборки открываем общий pom.xml, если он есть у корня проекта.
local function maven_root(buf)
    local module = vim.fs.root(buf, "pom.xml")
    if not module then return end
    local project = vim.fs.root(module, { "mvnw", ".mvn", ".git" })
    if project and vim.fn.filereadable(project .. "/pom.xml") == 1 then return project end
    return module
end

-- Сервер Eclipse включается только для сессий, запущенных с NVIM_JAVA_LSP=jdtls.
if vim.env.NVIM_JAVA_LSP == "jdtls" then
    local runtimes = {}
    -- Передаём JDT LS только установленные JDK, чтобы не было ссылок на удалённые версии.
    local function runtime(name, path, default)
        if path and vim.fn.isdirectory(path) == 1 then
            table.insert(runtimes, { name = name, path = path, default = default })
        end
    end
    -- Java 17 служит версией по умолчанию для проектов без явного выбора JDK.
    runtime("JavaSE-17", "/Library/Java/JavaVirtualMachines/zulu-17.jdk/Contents/Home", true)
    runtime("JavaSE-21", jdk21)
    runtime("JavaSE-26", vim.fn.expand("~/Library/Java/JavaVirtualMachines/openjdk-26/Contents/Home"))
    runtime("JavaSE-27", home)

    -- Подключаем расширения отладки и тестов. Runner и JaCoCo запускаются отдельно.
    local adapter_dir = vim.fn.stdpath("data") .. "/debug-adapters/"
    local bundles = vim.fn.glob(adapter_dir .. "java-debug/*.jar", false, true)
    for _, jar in ipairs(vim.fn.glob(adapter_dir .. "java-test/*.jar", false, true)) do
        local name = vim.fs.basename(jar)
        if name ~= "com.microsoft.java.test.runner-jar-with-dependencies.jar" and name ~= "jacocoagent.jar" then
            table.insert(bundles, jar)
        end
    end

    api.nvim_create_autocmd("FileType", {
        pattern = "java", group = api.nvim_create_augroup("JavaDebugTests", { clear = true }),
        -- Команды для ближайшего теста и всего класса доступны только в Java-буферах.
        callback = function(event)
            api.nvim_buf_create_user_command(event.buf, "DebugTest", 'lua require("jdtls").test_nearest_method()', {})
            api.nvim_buf_create_user_command(event.buf, "DebugTestClass", 'lua require("jdtls").test_class()', {})
        end,
    })

    -- JDT LS получает отдельный рабочий каталог для каждого проекта.
    vim.lsp.config("jdtls", {
        init_options = { bundles = bundles },
        -- Сначала ищем Maven, затем Gradle или Git. Для одиночного файла берём его каталог.
        root_dir = function(buf, start)
            start(maven_root(buf) or vim.fs.root(buf, { "settings.gradle", "settings.gradle.kts", "gradlew", ".git" })
                or vim.fs.dirname(api.nvim_buf_get_name(buf)))
        end,
        -- Храним служебные данные в кэше Neovim, чтобы не засорять рабочее дерево.
        cmd = function(dispatchers, config)
            local workspace = vim.fs.joinpath(vim.fn.stdpath("cache"), "jdtls", vim.fn.sha256(config.root_dir))
            return vim.lsp.rpc.start({
                "jdtls", "--java-executable", java,
                "--jvm-arg=-Djava.import.generatesMetadataFilesAtProjectRoot=false", "-data", workspace,
            }, dispatchers, { cwd = config.root_dir })
        end,
        -- Импортируем сборку Maven и автоматически применяем изменения её параметров.
        settings = { java = {
            configuration = { runtimes = runtimes, updateBuildConfiguration = "automatic" },
            import = { maven = { enabled = true } },
        } },
    })
    vim.lsp.enable("jdtls")
else
    -- Выбор цифрой в коротких списках используется и вне Java. Оставляем его с самого старта.
    require("intellij-lsp.select").setup()

    -- Для нового файла IntelliJ должен подписаться на BufNewFile до выбора шаблона.
    -- При открытии редактора без аргументов в каталоге сборки сохраняем ранний импорт.
    local group = api.nvim_create_augroup("LoadIntellijLsp", { clear = true })
    local markers = { "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle",
        "settings.gradle.kts", "BUILD.bazel", "MODULE.bazel" }

    -- Загружаем модули IntelliJ один раз, когда они понадобятся.
    local function load_intellij()
        api.nvim_clear_autocmds({ group = group })
        require("android_debug").setup_intellij()
        require("intellij-lsp").setup({
            -- Общий сервер для Java и Kotlin. Сохраняем тему, Git и поиск ссылок через grr.
            filetypes = { "java", "kotlin" },
            default_sdk = jdk21,
            colorscheme = false,
            git = false,
            references = false,
            -- Команды Java не занимают <leader>t и <leader>d.
            keymaps = { prefix = "<leader>j" },
            -- Автодополнением и сигнатурами управляет mini.completion.
            autotrigger = false,
            completeopt = false,
            enter_accepts_completion = false,
            signature_help = false,
            -- Оба сервера предоставляют одинаковые команды отладки тестов Java.
            on_attach = function(_, buf)
                if vim.bo[buf].filetype ~= "java" then return end
                api.nvim_buf_create_user_command(buf, "DebugTest", "IntellijLspTestDebug", {})
                -- Для запуска всего класса временно ставим курсор на имя класса.
                -- Игнорируем встроенный SQL, чтобы всегда искать узел в дереве Java.
                api.nvim_buf_create_user_command(buf, "DebugTestClass", function()
                    local node = vim.treesitter.get_node({ bufnr = buf, ignore_injections = true })
                    while node and node:type() ~= "class_declaration" do node = node:parent() end
                    local name = node and node:field("name")[1]
                    local win, view = api.nvim_get_current_win(), vim.fn.winsaveview()
                    if name then
                        local row, col = name:start()
                        api.nvim_win_set_cursor(win, { row + 1, col })
                    end
                    local ok, err = pcall(vim.cmd.IntellijLspTestDebug)
                    -- Возвращаем вид исходного окна даже при ошибке или открытии панели.
                    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
                        api.nvim_win_call(win, function() vim.fn.winrestview(view) end)
                    end
                    if not ok then error(err) end
                end, {})
            end,
        })
    end

    -- Начальный буфер может появиться раньше BufNew. Остальные файлы перехватим по событию.
    local first = vim.fn.argv(0) --[[@as string]]
    if first:match("%.java$") or first:match("%.kts?$")
        or (vim.fn.argc() == 0 and vim.fs.find(markers, { upward = true, type = "file" })[1]) then
        load_intellij()
    else
        -- Вызов по FileType покрывает буферы с вручную назначенным языком.
        api.nvim_create_autocmd({ "BufNew", "BufReadPre" }, {
            group = group, pattern = { "*.java", "*.kt", "*.kts" }, callback = load_intellij,
        })
        api.nvim_create_autocmd("FileType", {
            group = group, pattern = { "java", "kotlin" }, callback = load_intellij,
        })
        -- При вводе через stdin плагин должен пропустить автоматический импорт каталога.
        api.nvim_create_autocmd("StdinReadPost", {
            group = group, callback = function() vim.g.intellij_lsp_stdin_read = true end,
        })
        -- Сохраняем автодополнение команд при вводе «:» и прямые вызовы из скриптов.
        api.nvim_create_autocmd("CmdlineEnter", { group = group, pattern = ":", callback = load_intellij })
        api.nvim_create_autocmd("CmdUndefined", { group = group, pattern = "IntellijLsp*", callback = load_intellij })
    end
end

-- Для pom.xml запускаем сервер XML с расширением Maven на известном classpath.
local jars = vim.fs.joinpath(vim.fn.stdpath("data"), "lemminx-maven", "0.13.0", "*")
vim.lsp.config("lemminx_maven", {
    cmd = { java, "-cp", jars, "org.eclipse.lemminx.XMLServerLauncher" },
    filetypes = { "xml" },
    -- Обычный XML не нуждается в зависимостях Maven.
    root_dir = function(buf, start)
        if vim.fs.basename(api.nvim_buf_get_name(buf)) == "pom.xml" then start(maven_root(buf)) end
    end,
})
vim.lsp.enable("lemminx_maven")

-- Запускаем указанные цели в каталоге ближайшего модуля или повторяем запуск из терминала.
api.nvim_create_user_command("Maven", function(opts)
    local root = vim.b.maven_root or vim.fs.root(0, "pom.xml")
    if not root then
        vim.notify("Open a file in a Maven project first", vim.log.levels.WARN)
        return
    end
    -- Предпочитаем предоставленную проектом версию Maven, включая mvnw без права выполнения.
    local wrapper_dir = vim.fs.root(root, { "mvnw", ".git" })
    local wrapper = wrapper_dir and (wrapper_dir .. "/mvnw")
    local cmd = { "mvn" }
    if wrapper and vim.fn.filereadable(wrapper) == 1 then
        cmd = vim.fn.executable(wrapper) == 1 and { wrapper } or { "/bin/sh", wrapper }
    end
    vim.list_extend(cmd, opts.fargs)
    -- Сохраняем вывод в общей панели терминала, которая переключается через <leader>t.
    vim.cmd("botright 14new")
    local buf = api.nvim_get_current_buf()
    if vim.fn.jobstart(cmd, { term = true, cwd = root }) <= 0 then
        vim.cmd.close()
        vim.notify("Could not start Maven", vim.log.levels.ERROR)
        return
    end
    vim.b[buf].maven_root = root
    require("terminal_panel").attach(buf)
end, {
    nargs = "+", desc = "Run Maven goals for the current project",
    -- В подсказках оставляем только цели с уже набранным префиксом.
    complete = function(lead)
        local matches = {}
        for _, goal in ipairs({ "clean", "validate", "compile", "test", "package", "verify", "install", "dependency:tree" }) do
            if vim.startswith(goal, lead) then table.insert(matches, goal) end
        end
        return matches
    end,
})

-- Проверяем все сохранённые исходники проекта независимо от выбранного LSP.
require("java_diagnostics").setup(jdk21 or home)
