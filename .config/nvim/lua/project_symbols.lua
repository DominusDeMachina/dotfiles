local M = {}

-- Команда gs показывает символы активного документа перед остальными файлами проекта.
function M.open()
    local fzf = require("fzf-lua")
    local buf = vim.api.nvim_get_current_buf()
    local uri = vim.uri.from_buf(buf)
    local cwd = vim.fn.getcwd()

    -- Без поддержки workspace/symbol ограничиться поиском внутри документа.
    local function supports(method)
        return #vim.lsp.get_clients({ bufnr = buf, method = method }) > 0
    end

    if not supports("workspace/symbol") then
        return fzf.lsp_document_symbols({ jump1 = false })
    end

    -- Пока ждали ответы LSP, пользователь мог переключиться в другое окно.
    local function open_picker(documents)
        if vim.api.nvim_get_current_buf() ~= buf then return end
        local cancel, generation = nil, 0
        local paths = {}

        -- При закрытии окна или новом запросе отменить предыдущую работу.
        -- Счётчик защищает и от ответов, уже находящихся в очереди Neovim.
        local function stop()
            generation = generation + 1
            if cancel then cancel() end
            cancel = nil
        end

        -- FzfLua вызывает источник заново по мере ввода строки поиска.
        fzf.fzf_live(function(args)
            local query = args[1] or ""
            -- Сначала отдать локальные совпадения, не дожидаясь остальных серверов.
            return function(emit)
                stop()
                local request = generation
                local seen = {}
                -- Вычислять относительный путь один раз на файл. Если несколько
                -- серверов вернули один и тот же символ, показать его только один раз.
                local function emit_item(item)
                    local path = paths[item.filename]
                    if not path then
                        path = vim.fs.relpath(cwd, item.filename) or item.filename
                        paths[item.filename] = path
                    end
                    local entry = ("%s:%d:%d: %s"):format(path, item.lnum, item.col, item.text)
                    if not seen[entry] then
                        seen[entry] = true
                        emit(entry)
                    end
                end

                local matches = query == "" and documents or vim.fn.matchfuzzy(documents, query, { key = "text" })
                for _, item in ipairs(matches) do emit_item(item) end
                -- Преобразовать позиции каждого сервера с учётом его кодировки.
                cancel = vim.lsp.buf_request_all(buf, "workspace/symbol", { query = query }, function(responses)
                    if request ~= generation then return end
                    local project = {}
                    for id, response in pairs(responses) do
                        local client = vim.lsp.get_client_by_id(id)
                        if client and type(response.result) == "table" then
                            local locations = {}
                            for _, symbol in ipairs(response.result) do
                                local loc = symbol.location
                                if loc and loc.range and (loc.uri ~= uri or #documents == 0) then
                                    locations[#locations + 1] = { uri = loc.uri, range = loc.range, name = symbol.name }
                                end
                            end
                            for _, item in ipairs(vim.lsp.util.locations_to_items(locations, client.offset_encoding)) do
                                item.text = item.user_data.name
                                if item.user_data.uri == uri then emit_item(item)
                                else project[#project + 1] = item end
                            end
                        end
                    end
                    for _, item in ipairs(project) do emit_item(item) end
                    emit(nil)
                end)
            end
        end, {
            -- Отключить пересортировку, чтобы текущий документ оставался первым.
            prompt = "Symbols> ",
            cwd = cwd,
            previewer = "builtin",
            actions = { ["enter"] = fzf.actions.file_edit },
            fzf_opts = { ["--no-sort"] = true },
            winopts = { on_close = stop },
        })
    end

    -- Запросить список символов файла один раз на весь сеанс поиска.
    if not supports("textDocument/documentSymbol") then return open_picker({}) end
    vim.lsp.buf_request_all(buf, "textDocument/documentSymbol", { textDocument = { uri = uri } }, function(responses)
        if vim.api.nvim_get_current_buf() ~= buf then return end
        local documents = {}
        for id, response in pairs(responses) do
            local client = vim.lsp.get_client_by_id(id)
            if client and type(response.result) == "table" then
                vim.list_extend(documents, vim.lsp.util.symbols_to_items(response.result, buf, client.offset_encoding))
            end
        end
        open_picker(documents)
    end)
end

return M
