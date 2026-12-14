local M = {}
local api = vim.api
local python = vim.fn.stdpath("data") .. "/agent-ontology/parser-env/bin/python"
local script = vim.fn.stdpath("config") .. "/scripts/ontology_terms.py"
local projects = {}

local function refresh(buf)
    local ft = vim.bo[buf].filetype
    if (ft ~= "jason" and ft ~= "jacamo") or vim.bo[buf].buftype ~= "" then return end
    local file = api.nvim_buf_get_name(buf)
    if file == "" then return end
    local root = vim.fs.root(buf, function(name)
        return name:match("%.mas2j$") or name:match("%.jcm$")
    end) or vim.fs.dirname(file)
    vim.b[buf].ontology_root = root

    local paths, stamps = {}, {}
    for name, kind in vim.fs.dir(root) do
        local ext = name:lower():match("%.([^.]*)$")
        if kind == "file" and (ext == "owl" or ext == "rdf" or ext == "ttl") then
            local path = vim.fs.joinpath(root, name)
            local stat = vim.uv.fs_stat(path)
            if stat then
                table.insert(paths, path)
                stamps[name] = { stat.size, stat.mtime.sec, stat.mtime.nsec }
            end
        end
    end
    local previous = projects[root]
    if previous and vim.deep_equal(previous.stamps, stamps) then return end
    local project = { stamps = stamps, terms = {} }
    projects[root] = project
    if #paths == 0 then return end
    local cmd = vim.list_extend({ python, "-I", "-B", script }, paths)
    vim.system(cmd, { text = true, timeout = 15000 }, vim.schedule_wrap(function(result)
        if projects[root] ~= project then return end
        if result.code == 0 then project.terms = vim.json.decode(result.stdout) end
        if result.code ~= 0 or result.stderr ~= "" then
            vim.notify("Ontology completion: " .. (result.stderr or ""):sub(1, 250), vim.log.levels.WARN)
        end
    end))
end

function M.setup()
    local group = api.nvim_create_augroup("AgentOntologyCompletion", { clear = true })
    api.nvim_create_autocmd({ "BufEnter", "FileType", "FocusGained", "InsertEnter" }, {
        group = group,
        callback = function(event) refresh(event.buf) end,
    })
end

function M.append(items, base, seen)
    local project = projects[vim.b.ontology_root]
    if not project or base == "" then return end
    -- mini.completion moves the cursor to the start of the partial word.
    local before = api.nvim_get_current_line():sub(1, api.nvim_win_get_cursor(0)[2])
    local _, quotes = before:gsub("\\.", ""):gsub('"', "")
    if quotes % 2 == 0 then return end
    local prefix = base:lower()
    for _, term in ipairs(project.terms) do
        local name, kind, source = unpack(term)
        if not seen[name] and vim.startswith(name:lower(), prefix) then
            seen[name] = true
            table.insert(items, {
                label = name,
                kind = vim.lsp.protocol.CompletionItemKind[kind],
                labelDetails = { description = source },
            })
        end
    end
end

return M
