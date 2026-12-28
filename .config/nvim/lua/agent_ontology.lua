local api = vim.api
local lint = require("lint")

-- Инструменты агентов живут отдельно от системных JDK и Python.
local data = vim.fn.stdpath("data") .. "/agent-ontology"
local bin = data .. "/bin/"
local scripts = vim.fn.stdpath("config") .. "/scripts/"
local java_home = "/usr/libexec/java_home"
local jacamo = data .. "/jacamo-1.3.1.jar"
local jason = vim.fn.expand("~/jason-bin-3.3.3/bin/jason")
require("jason").setup({ cmd = scripts .. "jason-cli", jar = jason })

-- nvim-lint запрашивает путь в контексте проверяемого буфера, включая новый файл.
local function current_file()
    return api.nvim_buf_get_name(0)
end

-- Обновление JAR или исходника плагина должно сбросить кэш JasonLint.
local function stamp(path)
    local stat = vim.uv.fs_stat(path)
    if not stat then return path end
    return table.concat({ path, stat.size, stat.mtime.sec, stat.mtime.nsec }, ":")
end

-- Системный javac может быть старше Jason. Компилируем в фоне тем же JDK 21+,
-- что и для проверки. Байткод Java 21 подходит и последующим версиям JDK.
local attempted_key
local function jason_checker()
    local script = require("jason.lint").script
    local key = vim.fn.sha256(stamp(jason) .. "|" .. stamp(script)):sub(1, 16)
    local dir = vim.fn.stdpath("cache") .. "/jason.nvim/lint-21-" .. key
    if vim.uv.fs_stat(dir .. "/JasonLint.class") then
        return jason .. ":" .. dir, "JasonLint"
    end

    -- Не запускаем javac повторно при каждом сохранении, даже если кэш недоступен.
    -- Пока класса нет, java выполняет исходник напрямую.
    if attempted_key == key then return jason, script end
    attempted_key = key
    if not pcall(vim.fn.mkdir, dir, "p") then return jason, script end
    local tmp = vim.uv.fs_mkdtemp(dir .. "/build-XXXXXX")
    if not tmp then return jason, script end

    -- Другие процессы Neovim увидят только полностью записанный класс.
    local function publish(result)
        if result.code == 0 then
            vim.uv.fs_rename(tmp .. "/JasonLint.class", dir .. "/JasonLint.class")
        end
        vim.uv.fs_rmdir(tmp)
    end
    local cmd = { java_home, "-v", "21+", "--exec", "javac", "-proc:none",
        "--release", "21", "-cp", jason, "-d", tmp, script }
    if not pcall(vim.system, cmd, { timeout = 15000 }, publish) then vim.uv.fs_rmdir(tmp) end
    return jason, script
end

-- Формат сообщений Jason сохраняет уровень ошибки и координаты в буфере.
local parse_jason = require("lint.parser").from_pattern("^.-:(%d+):(%d+): (%a+): (.*)$",
    { "lnum", "col", "severity", "message" },
    { error = vim.diagnostic.severity.ERROR, warning = vim.diagnostic.severity.WARN },
    { source = "Jason parser" })

-- Проверяем содержимое stdin. Для коротких запусков JVM ограничиваем JIT и используем Serial GC.
lint.linters.jason_parser = function()
    local classpath, checker = jason_checker()
    return {
        cmd = java_home,
        args = {
            "-v", "21+", "--exec", "java", "-XX:+UseSerialGC", "-XX:TieredStopAtLevel=1",
            "-cp", classpath, checker, "--stdin", current_file,
        },
        stdin = true, append_fname = false, ignore_exitcode = true, parser = parse_jason,
    }
end
lint.linters_by_ft.jason = { "jason_parser" }

-- RDFLib и FastOBO дополняют диагностику LSP. Изолируем Python от модулей проекта.
for filetype, source in pairs({ n3 = "RDFLib", obo = "FastOBO" }) do
    local name = filetype .. "_parser"
    lint.linters[name] = {
        cmd = data .. "/parser-env/bin/python",
        args = { "-I", "-B", scripts .. "lint_ontology.py", current_file },
        stdin = true,
        parser = require("lint.parser").from_pattern("^(%d+):(%d+): (.*)$",
            { "lnum", "col", "message" }, nil, { source = source, severity = vim.diagnostic.severity.ERROR }),
    }
    lint.linters_by_ft[filetype] = { name }
end

-- В .owl различаем Manchester и XML по первой содержательной строке заголовка.
local function owl_filetype(_, buf)
    for _, line in ipairs(api.nvim_buf_get_lines(buf, 0, 200, false)) do
        local first = vim.trim(line)
        if first ~= "" and not first:match("^#") then
            if first:match("^Prefix:") or first:match("^Ontology:") or first:match("^Class:") then
                return "manchester"
            end
            break
        end
    end
    return "owl"
end

-- По этим типам подключаются парсеры, автодополнение и языковые серверы.
vim.filetype.add({ extension = {
    asl = "jason", jcm = "jacamo", owl = owl_filetype, omn = "manchester",
    rdf = "rdfxml", owx = "owlxml", ttl = "turtle", nt = "ntriples",
    n3 = "n3", jsonld = "jsonld", obo = "obo",
} })

api.nvim_create_autocmd("BufWritePost", {
    group = api.nvim_create_augroup("OwlSerialization", { clear = true }),
    pattern = "*.owl",
    -- В новом файле заголовок появляется только к моменту первого сохранения.
    callback = function(event)
        local opts = vim.bo[event.buf]
        if opts.filetype == "owl" or opts.filetype == "manchester" then
            local detected = owl_filetype(nil, event.buf)
            if opts.filetype ~= detected then opts.filetype = detected end
        end
    end,
})

api.nvim_create_autocmd("FileType", {
    group = api.nvim_create_augroup("OntologyModelines", { clear = true }),
    pattern = { "turtle", "n3", "manchester", "owl", "sparql" },
    -- Запись «@prefix ex: ...» в RDF может быть ошибочно принята за modeline.
    callback = function(event) vim.bo[event.buf].modeline = false end,
})

-- Для одиночного файла ограничиваем рабочую область LSP каталогом этого файла.
local function file_directory(buf, on_dir)
    on_dir(vim.fs.dirname(api.nvim_buf_get_name(buf)))
end

-- Создаём обработчик root_dir с приоритетами маркеров для конкретного сервера.
local function root_or_directory(markers)
    -- Сначала ищем маркер проекта, затем используем каталог самого файла.
    return function(buf, on_dir)
        local root = vim.fs.root(buf, markers)
        if root then on_dir(root) else file_directory(buf, on_dir) end
    end
end

-- Любой проект Jason или JaCaMo важнее общего корня Git.
local function agent_marker(name)
    return name:match("%.mas2j$") or name:match("%.jcm$")
end
vim.lsp.config("jason_ls", {
    root_dir = root_or_directory({ agent_marker, ".git" }),
})

-- У форматов онтологий общий принцип выбора корня, но разные языковые серверы.
local ontology_root = root_or_directory({ "turtle-lsp.json", "catalog-v001.xml", ".git" })
vim.lsp.config("turtle_lsp", {
    cmd = { bin .. "turtle-lsp" },
    filetypes = { "sparql", "turtle", "ntriples", "jsonld", "rdfxml", "owl", "owlxml" },
    root_dir = ontology_root,
})
vim.lsp.config("owl_ms", {
    cmd = { bin .. "owl-ms-language-server" }, filetypes = { "manchester" }, root_dir = ontology_root,
})
vim.lsp.config("swls_n3", {
    cmd = { bin .. "swls" }, filetypes = { "n3" }, root_dir = ontology_root,
})
vim.lsp.config("strixonomy", {
    cmd = { bin .. "strixonomy-lsp" }, filetypes = { "obo" }, root_dir = ontology_root,
})

-- EFM запускает штатный парсер JaCaMo через CheckJcm и подсказывает ключевые слова.
local classpath = data .. ":" .. jacamo
local jcm_keywords = "mas agent instances ag-arch ag-class ag-bb-class beliefs goals node host focus join roles in "
    .. "uses class-path asl-path java-path org-path platform debug package running workspace artifact focused-by "
    .. "agents organisation group responsible-for scheme players situated institution workspaces"
vim.lsp.config("jacamo_efm", {
    cmd = { bin .. "efm-langserver" }, filetypes = { "jacamo" },
    root_dir = file_directory,
    init_options = { completion = true },
    settings = { languages = { jacamo = { {
        lintCommand = java_home .. " -v '21+' --exec java -XX:TieredStopAtLevel=1 -cp "
            .. vim.fn.shellescape(classpath) .. " CheckJcm",
        lintStdin = true, lintAfterOpen = true, lintSource = "JaCaMo parser", lintFormats = { "%l:%c: %m" },
        completionCommand = "printf '%s\\n' " .. jcm_keywords, completionStdin = true,
    } } } },
})
vim.lsp.enable({ "jason_ls", "jacamo_efm", "turtle_lsp", "owl_ms", "swls_n3", "strixonomy" })

-- Открываем вывод снизу и убираем пустое окно, если процесс не запустился.
local function run_terminal(cmd, name, cwd)
    vim.cmd("botright 14new")
    local ok, job = pcall(vim.fn.jobstart, cmd, { cwd = cwd, term = true })
    if not ok or job <= 0 then
        vim.cmd.close()
        vim.notify("Could not start " .. name, vim.log.levels.ERROR)
    end
end

-- Передаём текст запроса прямо из буфера, включая несохранённые изменения.
local function sparql_run(opts)
    local file = vim.fn.fnamemodify(opts.fargs[1], ":p")
    if vim.fn.filereadable(file) == 0 then
        vim.notify("RDF file not found: " .. file, vim.log.levels.ERROR)
        return
    end
    local query = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    run_terminal({ data .. "/parser-env/bin/sparqlquery", file, "-q", query }, "sparqlquery")
end

-- JaCaMo читает .jcm с диска. Сохраняем изменения и выбираем способ запуска проекта.
local function jacamo_run()
    vim.cmd.update()
    local file = current_file()
    local cwd = vim.fs.dirname(file)
    local cmd = { java_home, "-v", "21+", "--exec", "java" }
    if vim.uv.fs_stat(cwd .. "/build.gradle") or vim.uv.fs_stat(cwd .. "/build.gradle.kts") then
        vim.list_extend(cmd, { "-jar", jacamo, file })
    else
        vim.list_extend(cmd, { "-cp", jacamo, "jacamo.infra.JaCaMoLauncher", file,
            "--log-conf", "$jason/templates/console-logging.properties" })
    end
    run_terminal(cmd, "JaCaMo", cwd)
end

api.nvim_create_autocmd("FileType", {
    pattern = "sparql", group = api.nvim_create_augroup("LocalSparqlQueries", { clear = true }),
    -- Команда принимает путь к одному локальному RDF-файлу.
    callback = function(event)
        api.nvim_buf_create_user_command(event.buf, "SparqlRun", sparql_run,
            { nargs = 1, complete = "file", desc = "Run this SPARQL query on a local RDF file" })
    end,
})

api.nvim_create_autocmd("FileType", {
    pattern = "jacamo", group = api.nvim_create_augroup("JacamoRuntime", { clear = true }),
    -- Ограничиваем команду запуска буферами с описанием многоагентной системы.
    callback = function(event)
        api.nvim_buf_create_user_command(event.buf, "JacamoRun", jacamo_run,
            { desc = "Run the current JaCaMo multi-agent system" })
    end,
})
