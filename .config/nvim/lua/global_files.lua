local fzf = require("fzf-lua")
local launch_dir = vim.fn.getcwd(-1, -1)

local function project_root()
    return vim.fs.root(launch_dir, ".git") or launch_dir
end

local function recent_files(opts)
    opts = opts or {}
    local cwd = opts.cwd or project_root()
    -- Read history with the same readability checks and ordering as :FzfLua oldfiles.
    local _, history = fzf.oldfiles({
        _start = false,
        cwd = cwd,
        cwd_only = true,
        ignore_current_buffer = true,
        include_current_session = true,
        file_icons = false,
        git_icons = false,
    })
    local files = require("fzf-lua.providers.files").get_files_cmd(
        vim.tbl_extend("force", fzf.config.globals.files, opts)
    )
    -- Scan the project once. Print direct children first, then descendants, then other paths.
    local relative_dir = vim.fs.relpath(cwd, launch_dir)
    local prefix = relative_dir == "." and "" or relative_dir and relative_dir .. "/"
    if prefix then
        local script = vim.fn.stdpath("config") .. "/scripts/order_project_files.awk"
        files = files .. " | env LOCAL_PREFIX=" .. vim.fn.shellescape(prefix) .. " awk -f " .. vim.fn.shellescape(script)
    end
    local raw_cmd = ([[ ( %s; %s ) | awk '{sub(/^\.\//, "")} !seen[$0]++' ]]):format(history, files)
    return fzf.files(vim.tbl_extend("force", opts, { cwd = cwd, raw_cmd = raw_cmd }))
end

local function search_home(_, opts)
    fzf.files({
        cwd = vim.uv.os_homedir(),
        cwd_prompt = false,
        prompt = "Global (~)> ",
        query = opts.last_query,
        actions = {
            ["ctrl-g"] = function(_, home_opts)
                fzf.global({ query = home_opts.last_query })
            end,
        },
    })
end

return function()
    fzf.register_extension("recent_files_first", recent_files, {}, true)
    fzf.register_extension("project_live_grep", function(opts)
        return fzf.live_grep(vim.tbl_extend("keep", opts or {}, { cwd = project_root() }))
    end, {}, true)
    fzf.setup({
        global = {
            actions = { ["ctrl-g"] = search_home },
            pickers = function()
                local pickers = fzf.defaults.global.pickers()
                pickers[1] = { "recent_files_first", desc = "Project files, recent first" }
                return pickers
            end,
            fzf_opts = { ["--no-sort"] = true },
        },
    })
end
