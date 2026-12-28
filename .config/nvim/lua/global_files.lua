-- Поиск по проекту привязан к каталогу запуска даже после :cd и :lcd.
local fzf
local launch_dir = vim.fn.getcwd(-1, -1)

-- Проверять наличие .git при поиске, чтобы видеть и только что созданный репозиторий.
local function project_root()
    return vim.fs.root(launch_dir, ".git") or launch_dir
end

-- Объединить недавние файлы и один проход по проекту, сохраняя порядок первого появления.
local function recent_files(opts)
    opts = opts or {}
    local cwd = opts.cwd or project_root()
    -- Получить команду oldfiles с её проверками доступности, не открывая второе окно.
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
    -- Сначала показать текущую папку, затем её подпапки и остальную часть проекта.
    local relative_dir = vim.fs.relpath(cwd, launch_dir)
    local prefix = relative_dir == "." and "" or relative_dir and relative_dir .. "/"
    if prefix then
        local script = vim.fn.stdpath("config") .. "/scripts/order_project_files.awk"
        files = files .. " | env LOCAL_PREFIX=" .. vim.fn.shellescape(prefix) .. " awk -f " .. vim.fn.shellescape(script)
    end
    local raw_cmd = ([[ ( %s; %s ) | awk '{sub(/^\.\//, "")} !seen[$0]++' ]]):format(history, files)
    return fzf.files(vim.tbl_extend("force", opts, { cwd = cwd, raw_cmd = raw_cmd }))
end

-- Ctrl-G расширяет область поиска до домашнего каталога без потери запроса.
local function search_home(_, opts)
    fzf.files({
        cwd = vim.uv.os_homedir(),
        cwd_prompt = false,
        prompt = "Global (~)> ",
        query = opts.last_query,
        actions = {
            -- Повторное нажатие возвращает к поиску по проекту.
            ["ctrl-g"] = function(_, home_opts)
                fzf.global({ query = home_opts.last_query })
            end,
        },
    })
end

-- Стандартная команда :FzfLua и вызовы из Lua используют один модуль.
-- При первом require подгрузить его настоящий init.lua и расширить настройки.
-- До первого поиска не нужны тяжёлые модули FzfLua и отдельный сокет RPC.
package.preload["fzf-lua"] = function(name)
    -- Снять одноразовый загрузчик и служебную метку require перед обычной
    -- загрузкой. Профили fzf.setup сами обращаются к require("fzf-lua").
    package.preload[name], package.loaded[name] = nil, nil
    fzf = require(name)
    fzf.register_extension("recent_files_first", recent_files, {}, true)
    -- Ограничить живой поиск корнем проекта, если вызывающий код не задал cwd.
    fzf.register_extension("project_live_grep", function(opts)
        return fzf.live_grep(vim.tbl_extend("keep", opts or {}, { cwd = project_root() }))
    end, {}, true)
    fzf.setup({
        global = {
            actions = { ["ctrl-g"] = search_home },
            -- Сохранить стандартные источники, заменив только первый.
            pickers = function()
                local pickers = fzf.defaults.global.pickers()
                pickers[1] = { "recent_files_first", desc = "Project files, recent first" }
                return pickers
            end,
            -- Сортировку задаёт порядок путей в потоке, а не вес совпадения.
            fzf_opts = { ["--no-sort"] = true },
        },
    })
    return fzf
end
