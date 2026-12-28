local M = {}
local api = vim.api

-- RDFLib запускается в отдельном окружении. Буферы одного проекта делят словарь.
local python = vim.fn.stdpath("data") .. "/agent-ontology/parser-env/bin/python"
local script = vim.fn.stdpath("config") .. "/scripts/ontology_terms.py"
local projects = {}

-- Для .asl ищем ближайшее описание системы. Без него берём каталог файла.
local function project_marker(name)
    return name:match("%.mas2j$") or name:match("%.jcm$")
end

-- Изменение каталога указывает на создание, удаление или переименование файла.
-- Изменение содержимого отслеживаем отдельно по размеру и времени каждого файла.
local function stamp(path)
    local stat = vim.uv.fs_stat(path)
    return stat and { stat.size, stat.mtime.sec, stat.mtime.nsec } or nil
end

-- При повторном входе в Insert mode обычно достаточно статуса уже известных путей.
local function ontology_paths(root, previous)
    local dir_stamp = stamp(root)
    if previous and dir_stamp and vim.deep_equal(previous.dir_stamp, dir_stamp) then
        return previous.paths, dir_stamp
    end
    local paths = {}
    for name, kind in vim.fs.dir(root) do
        local ext = name:lower():match("%.([^.]*)$")
        if kind == "file" and (ext == "owl" or ext == "rdf" or ext == "ttl") then
            paths[#paths + 1] = vim.fs.joinpath(root, name)
        end
    end
    return paths, dir_stamp
end

-- Группируем по первому байту префикса, сохраняя порядок подсказок из Python.
-- Приведение к нижнему регистру выполняется один раз при загрузке словаря.
local function index_terms(terms)
    local index = {}
    for _, term in ipairs(terms) do
        local lower = term[1]:lower()
        local key = lower:byte()
        local bucket = index[key] or {}
        bucket[#bucket + 1] = { name = term[1], kind = term[2], source = term[3], lower = lower }
        index[key] = bucket
    end
    return index
end

-- Запускаем парсер только при изменениях в файлах онтологий.
local function refresh(root)
    local previous = projects[root]
    local paths, dir_stamp = ontology_paths(root, previous)
    local stamps = {}
    for _, path in ipairs(paths) do stamps[path] = stamp(path) end
    if previous and vim.deep_equal(previous.stamps, stamps) then
        previous.paths, previous.dir_stamp = paths, dir_stamp
        return
    end

    local project = { stamps = stamps, paths = paths, dir_stamp = dir_stamp, index = {} }
    projects[root] = project
    if #paths == 0 then return end
    -- Пока идёт разбор, оставляем доступными последние успешные подсказки.
    if previous then project.index = previous.index end
    local cmd = vim.list_extend({ python, "-I", "-B", script }, paths)
    -- Устаревший ответ не должен заменять словарь для более свежей версии файла.
    local function on_result(result)
        if projects[root] ~= project then return end
        local ok, terms = pcall(vim.json.decode, result.stdout or "")
        if result.code == 0 and ok and type(terms) == "table" then
            project.index = index_terms(terms)
        else
            project.stamps = nil -- После сбоя или таймаута повторим попытку при следующем входе.
        end
        local message = result.stderr or ""
        if not project.stamps or message ~= "" then
            if message == "" then message = "Could not read terms (exit " .. result.code .. ")" end
            vim.notify("Ontology completion: " .. message:sub(1, 250), vim.log.levels.WARN)
        end
    end
    local ok, err = pcall(vim.system, cmd, { text = true, timeout = 15000 }, vim.schedule_wrap(on_result))
    if not ok then on_result({ code = -1, stderr = tostring(err) }) end
end

-- Объединяем соседние FileType и BufEnter, а проверку диска выносим из обработки клавиш.
function M.setup()
    local pending = {}
    local group = api.nvim_create_augroup("AgentOntologyCompletion", { clear = true })
    api.nvim_create_autocmd({ "BufEnter", "FileType", "FocusGained", "InsertEnter", "BufFilePost" }, {
        group = group,
        -- После переименования или возврата к файлу заново определяем корень проекта.
        callback = function(event)
            local buf = event.buf
            local ft = vim.bo[buf].filetype
            if ft ~= "jason" and ft ~= "jacamo" then
                if event.event == "FileType" then vim.b[buf].ontology_root = nil end
                return
            end
            if vim.bo[buf].buftype ~= "" then return end
            local queued = pending[buf] ~= nil
            pending[buf] = pending[buf] or event.event ~= "InsertEnter"
            if queued then return end
            -- К моменту выполнения буфер может быть закрыт или сменить тип.
            vim.schedule(function()
                local rescan = pending[buf]
                pending[buf] = nil
                if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" then return end
                local current = vim.bo[buf].filetype
                if current ~= "jason" and current ~= "jacamo" then return end
                local file = api.nvim_buf_get_name(buf)
                if file == "" then return end
                local root = not rescan and vim.b[buf].ontology_root
                    or vim.fs.root(buf, project_marker) or vim.fs.dirname(file)
                vim.b[buf].ontology_root = root
                refresh(root)
            end)
        end,
    })
end

-- Вставляем термины только в строковые литералы и исключаем уже предложенные имена.
function M.append(items, base, seen)
    local project = projects[vim.b.ontology_root]
    if not project or base == "" then return end
    local prefix = base:lower()
    local bucket = project.index[prefix:byte()]
    if not bucket then return end

    -- mini.completion сдвигает курсор к началу слова. Экранированные кавычки пропускаем.
    local before = api.nvim_get_current_line():sub(1, api.nvim_win_get_cursor(0)[2])
    local _, quotes = before:gsub("\\.", ""):gsub('"', "")
    if quotes % 2 == 0 then return end
    for _, term in ipairs(bucket) do
        if not seen[term.name] and vim.startswith(term.lower, prefix) then
            seen[term.name] = true
            items[#items + 1] = {
                label = term.name,
                kind = vim.lsp.protocol.CompletionItemKind[term.kind],
                labelDetails = { description = term.source },
            }
        end
    end
end

return M
