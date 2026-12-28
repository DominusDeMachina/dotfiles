local java = "/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home/bin/java"
local jdk21 = vim.fn.glob(vim.fn.expand("~/.gradle/jdks/*/jdk-21*/Contents/Home"), false, true)[1]

local function maven_root(buf)
    local module = vim.fs.root(buf, "pom.xml")
    if not module then return end
    local project = vim.fs.root(module, { "mvnw", ".mvn", ".git" })
    if project and vim.fn.filereadable(project .. "/pom.xml") == 1 then return project end
    return module
end

-- Use NVIM_JAVA_LSP=jdtls nvim for a session with the Eclipse server.
if vim.env.NVIM_JAVA_LSP == "jdtls" then
    vim.pack.add({ "https://github.com/mfussenegger/nvim-jdtls" })

    local runtimes = {}
    local function runtime(name, path, default)
        if path and vim.fn.isdirectory(path) == 1 then
            table.insert(runtimes, { name = name, path = path, default = default })
        end
    end
    runtime("JavaSE-17", "/Library/Java/JavaVirtualMachines/zulu-17.jdk/Contents/Home", true)
    runtime("JavaSE-21", jdk21)
    runtime("JavaSE-26", vim.fn.expand("~/Library/Java/JavaVirtualMachines/openjdk-26/Contents/Home"))
    runtime("JavaSE-27", vim.fs.dirname(vim.fs.dirname(java)))

    local adapter_dir = vim.fn.stdpath("data") .. "/debug-adapters/"
    local bundles = vim.fn.glob(adapter_dir .. "java-debug/*.jar", false, true)
    for _, jar in ipairs(vim.fn.glob(adapter_dir .. "java-test/*.jar", false, true)) do
        local name = vim.fs.basename(jar)
        if name ~= "com.microsoft.java.test.runner-jar-with-dependencies.jar" and name ~= "jacocoagent.jar" then
            table.insert(bundles, jar)
        end
    end
    vim.api.nvim_create_autocmd("FileType", {
        pattern = "java", group = vim.api.nvim_create_augroup("JavaDebugTests", { clear = true }),
        callback = function(event)
            vim.api.nvim_buf_create_user_command(event.buf, "DebugTest", function() require("jdtls").test_nearest_method() end, {})
            vim.api.nvim_buf_create_user_command(event.buf, "DebugTestClass", function() require("jdtls").test_class() end, {})
        end,
    })

    vim.lsp.config("jdtls", {
        init_options = { bundles = bundles },
        root_dir = function(buf, start)
            start(maven_root(buf) or vim.fs.root(buf, { "settings.gradle", "settings.gradle.kts", "gradlew", ".git" })
                or vim.fs.dirname(vim.api.nvim_buf_get_name(buf)))
        end,
        cmd = function(dispatchers, config)
            local workspace = vim.fs.joinpath(vim.fn.stdpath("cache"), "jdtls", vim.fn.sha256(config.root_dir))
            return vim.lsp.rpc.start({
                "jdtls", "--java-executable", java,
                "--jvm-arg=-Djava.import.generatesMetadataFilesAtProjectRoot=false", "-data", workspace,
            }, dispatchers, { cwd = config.root_dir })
        end,
        settings = { java = {
            configuration = { runtimes = runtimes, updateBuildConfiguration = "automatic" },
            import = { maven = { enabled = true } },
        } },
    })
    vim.lsp.enable("jdtls")
else
    vim.pack.add({ "https://github.com/JetBrains/intellij-lsp.nvim" })
    require("intellij-lsp").setup({
        filetypes = { "java", "kotlin" },
        default_sdk = jdk21,
        colorscheme = false,
        git = false,
        references = false, -- keep grr in fzf-lua
        keymaps = { prefix = "<leader>j" }, -- keep <leader>t and <leader>d
        -- mini.completion handles automatic completion and signature help.
        autotrigger = false,
        completeopt = false,
        enter_accepts_completion = false,
        signature_help = false,
        on_attach = function(_, buf)
            if vim.bo[buf].filetype ~= "java" then return end
            vim.api.nvim_buf_create_user_command(buf, "DebugTest", "IntellijLspTestDebug", {})
            vim.api.nvim_buf_create_user_command(buf, "DebugTestClass", function()
                -- The IntelliJ command picks the enclosing method unless invoked on the class.
                local node = vim.treesitter.get_node({ bufnr = buf, ignore_injections = true })
                while node and node:type() ~= "class_declaration" do node = node:parent() end
                local name = node and node:field("name")[1]
                local view = vim.fn.winsaveview()
                if name then
                    local row, col = name:start()
                    vim.api.nvim_win_set_cursor(0, { row + 1, col })
                end
                vim.cmd.IntellijLspTestDebug()
                vim.fn.winrestview(view)
            end, {})
        end,
    })
end

local jars = vim.fs.joinpath(vim.fn.stdpath("data"), "lemminx-maven", "0.13.0", "*")
vim.lsp.config("lemminx_maven", {
    cmd = { java, "-cp", jars, "org.eclipse.lemminx.XMLServerLauncher" },
    filetypes = { "xml" },
    root_dir = function(buf, start)
        if vim.fs.basename(vim.api.nvim_buf_get_name(buf)) == "pom.xml" then start(maven_root(buf)) end
    end,
})
vim.lsp.enable("lemminx_maven")

vim.api.nvim_create_user_command("Maven", function(opts)
    local root = vim.b.maven_root or vim.fs.root(0, "pom.xml")
    if not root then
        vim.notify("Open a file in a Maven project first", vim.log.levels.WARN)
        return
    end
    local wrapper_dir = vim.fs.root(root, { "mvnw", ".git" })
    local wrapper = wrapper_dir and (wrapper_dir .. "/mvnw")
    local cmd = { "mvn" }
    if wrapper and vim.fn.filereadable(wrapper) == 1 then
        cmd = vim.fn.executable(wrapper) == 1 and { wrapper } or { "/bin/sh", wrapper }
    end
    vim.list_extend(cmd, opts.fargs)
    vim.cmd("botright 14new")
    local buf = vim.api.nvim_get_current_buf()
    if vim.fn.jobstart(cmd, { term = true, cwd = root }) <= 0 then
        vim.cmd.close()
        vim.notify("Could not start Maven", vim.log.levels.ERROR)
        return
    end
    vim.b[buf].maven_root = root
    require("terminal_panel").attach(buf)
end, {
    nargs = "+", desc = "Run Maven goals for the current project",
    complete = function(lead)
        return vim.tbl_filter(function(goal) return vim.startswith(goal, lead) end,
            { "clean", "validate", "compile", "test", "package", "verify", "install", "dependency:tree" })
    end,
})

require("java_diagnostics").setup(jdk21 or vim.fs.dirname(vim.fs.dirname(java)))
