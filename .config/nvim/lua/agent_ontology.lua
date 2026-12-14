local api = vim.api
local data = vim.fn.stdpath("data") .. "/agent-ontology"
local bin = data .. "/bin/"
local lint = require("lint")

api.nvim_create_autocmd("PackChanged", {
    group = api.nvim_create_augroup("JasonServerBuild", { clear = true }),
    callback = function(event)
        if event.data.spec.name == "jason.nvim" and event.data.kind ~= "delete" then
            require("jason.server").build({ wait = true })
        end
    end,
})
vim.pack.add({
    "https://github.com/RayIci/jason.nvim",
    "https://github.com/vim-scripts/n3.vim",
})

local jason = vim.fn.expand("~/jason-bin-3.3.3/bin/jason")
require("jason").setup({ cmd = vim.fn.stdpath("config") .. "/scripts/jason-cli", jar = jason })

-- This Jason distribution and the JaCaMo parser require Java 21+.
-- Resolve it just for their processes so other projects can keep their JDK.
local java_home = "/usr/libexec/java_home"
lint.linters.jason_parser = {
    cmd = java_home,
    args = {
        "-v", "21+", "--exec", "java", "-XX:TieredStopAtLevel=1", "-cp", jason,
        require("jason.lint").script, "--stdin", function() return api.nvim_buf_get_name(0) end,
    },
    stdin = true, append_fname = false, ignore_exitcode = true,
    parser = require("lint.parser").from_pattern("^.-:(%d+):(%d+): (%a+): (.*)$",
        { "lnum", "col", "severity", "message" },
        { error = vim.diagnostic.severity.ERROR, warning = vim.diagnostic.severity.WARN },
        { source = "Jason parser" }),
}
lint.linters_by_ft.jason = { "jason_parser" }

for filetype, source in pairs({ n3 = "RDFLib", obo = "FastOBO" }) do
    local name = filetype .. "_parser"
    lint.linters[name] = {
        cmd = data .. "/parser-env/bin/python",
        args = { vim.fn.stdpath("config") .. "/scripts/lint_ontology.py", function() return api.nvim_buf_get_name(0) end },
        stdin = true,
        parser = require("lint.parser").from_pattern("^(%d+):(%d+): (.*)$",
            { "lnum", "col", "message" }, nil, { source = source, severity = vim.diagnostic.severity.ERROR }),
    }
    lint.linters_by_ft[filetype] = { name }
end

local function owl_filetype(_, buf)
    for _, line in ipairs(api.nvim_buf_get_lines(buf, 0, math.min(200, api.nvim_buf_line_count(buf)), false)) do
        local first = vim.trim(line)
        if first ~= "" and not first:match("^#") then
            if first:match("^Prefix:%s*") or first:match("^Ontology:%s*") or first:match("^Class:%s*") then
                return "manchester"
            end
            break
        end
    end
    return "owl"
end

vim.filetype.add({ extension = {
    asl = "jason", jcm = "jacamo", owl = owl_filetype, omn = "manchester",
    rdf = "rdfxml", owx = "owlxml", ttl = "turtle", nt = "ntriples",
    n3 = "n3", jsonld = "jsonld", obo = "obo",
} })

-- A new .owl buffer has no header until its first save.
api.nvim_create_autocmd("BufWritePost", {
    group = api.nvim_create_augroup("OwlSerialization", { clear = true }),
    pattern = "*.owl",
    callback = function(event)
        local opts = vim.bo[event.buf]
        if opts.filetype == "owl" or opts.filetype == "manchester" then
            local detected = owl_filetype(nil, event.buf)
            if opts.filetype ~= detected then opts.filetype = detected end
        end
    end,
})

-- A common RDF prefix declaration ("@prefix ex: ...") looks like a Vim modeline.
api.nvim_create_autocmd("FileType", {
    group = api.nvim_create_augroup("OntologyModelines", { clear = true }),
    pattern = { "turtle", "n3", "manchester", "owl", "sparql" },
    callback = function(event) vim.bo[event.buf].modeline = false end,
})

local function root_or_directory(markers)
    return function(buf, on_dir)
        on_dir(vim.fs.root(buf, markers) or vim.fs.dirname(api.nvim_buf_get_name(buf)))
    end
end

vim.lsp.config("jason_ls", {
    root_dir = root_or_directory({ function(name) return name:match("%.mas2j$") or name:match("%.jcm$") end, ".git" }),
})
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

local classpath = data .. ":" .. data .. "/jacamo-1.3.1.jar"
local jcm_keywords = "mas agent instances ag-arch ag-class ag-bb-class beliefs goals node host focus join roles in "
    .. "uses class-path asl-path java-path org-path platform debug package running workspace artifact focused-by "
    .. "agents organisation group responsible-for scheme players situated institution workspaces"
vim.lsp.config("jacamo_efm", {
    cmd = { bin .. "efm-langserver" }, filetypes = { "jacamo" },
    root_dir = function(buf, on_dir) on_dir(vim.fs.dirname(api.nvim_buf_get_name(buf))) end,
    init_options = { completion = true },
    settings = { languages = { jacamo = { {
        lintCommand = java_home .. " -v '21+' --exec java -XX:TieredStopAtLevel=1 -cp "
            .. vim.fn.shellescape(classpath) .. " CheckJcm",
        lintStdin = true, lintAfterOpen = true, lintSource = "JaCaMo parser", lintFormats = { "%l:%c: %m" },
        completionCommand = "printf '%s\\n' " .. jcm_keywords, completionStdin = true,
    } } } },
})
vim.lsp.enable({ "jason_ls", "jacamo_efm", "turtle_lsp", "owl_ms", "swls_n3", "strixonomy" })

api.nvim_create_autocmd("FileType", {
    pattern = "sparql", group = api.nvim_create_augroup("LocalSparqlQueries", { clear = true }),
    callback = function(event)
        api.nvim_buf_create_user_command(event.buf, "SparqlRun", function(opts)
            local file = vim.fn.fnamemodify(opts.fargs[1], ":p")
            if vim.fn.filereadable(file) == 0 then
                vim.notify("RDF file not found: " .. file, vim.log.levels.ERROR)
                return
            end
            local query = table.concat(api.nvim_buf_get_lines(event.buf, 0, -1, false), "\n")
            vim.cmd("botright 14new")
            local job = vim.fn.jobstart({ data .. "/parser-env/bin/sparqlquery", file, "-q", query }, { term = true })
            if job <= 0 then
                vim.cmd.close()
                vim.notify("Could not start sparqlquery", vim.log.levels.ERROR)
            end
        end, { nargs = 1, complete = "file", desc = "Run this SPARQL query on a local RDF file" })
    end,
})

api.nvim_create_autocmd("FileType", {
    pattern = "jacamo", group = api.nvim_create_augroup("JacamoRuntime", { clear = true }),
    callback = function(event)
        api.nvim_buf_create_user_command(event.buf, "JacamoRun", function()
            vim.cmd.update()
            local file = api.nvim_buf_get_name(event.buf)
            local cwd = vim.fs.dirname(file)
            local jar = data .. "/jacamo-1.3.1.jar"
            local cmd = { java_home, "-v", "21+", "--exec", "java" }
            local has_build = vim.uv.fs_stat(cwd .. "/build.gradle") or vim.uv.fs_stat(cwd .. "/build.gradle.kts")
            if has_build then
                vim.list_extend(cmd, { "-jar", jar, file })
            else
                vim.list_extend(cmd, { "-cp", jar, "jacamo.infra.JaCaMoLauncher", file,
                    "--log-conf", "$jason/templates/console-logging.properties" })
            end
            vim.cmd("botright 14new")
            if vim.fn.jobstart(cmd, { cwd = cwd, term = true }) <= 0 then
                vim.cmd.close()
                vim.notify("Could not start JaCaMo", vim.log.levels.ERROR)
            end
        end, { desc = "Run the current JaCaMo multi-agent system" })
    end,
})
