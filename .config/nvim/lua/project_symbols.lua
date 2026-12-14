local M = {}

function M.open()
    local fzf = require("fzf-lua")
    local buf = vim.api.nvim_get_current_buf()
    local uri = vim.uri_from_bufnr(buf)
    local cwd = vim.fn.getcwd()
    local function supports(method)
        return #vim.lsp.get_clients({ bufnr = buf, method = method }) > 0
    end

    if not supports("workspace/symbol") then
        return fzf.lsp_document_symbols({ jump1 = false })
    end

    local function open_picker(documents)
        if vim.api.nvim_get_current_buf() ~= buf then return end
        local cancel
        fzf.fzf_live(function(args)
            local query = args[1] or ""
            return function(emit)
                if cancel then cancel() end
                local seen = {}
                local function emit_item(item)
                    local path = vim.fs.relpath(cwd, item.filename) or item.filename
                    local entry = ("%s:%d:%d: %s"):format(path, item.lnum, item.col, item.text)
                    if not seen[entry] then
                        seen[entry] = true
                        emit(entry)
                    end
                end

                local matches = query == "" and documents or vim.fn.matchfuzzy(documents, query, { key = "text" })
                for _, item in ipairs(matches) do emit_item(item) end
                cancel = vim.lsp.buf_request_all(buf, "workspace/symbol", { query = query }, function(responses)
                    local project = {}
                    for id, response in pairs(responses) do
                        local client = vim.lsp.get_client_by_id(id)
                        if client and type(response.result) == "table" then
                            local locations = {}
                            for _, symbol in ipairs(response.result) do
                                local loc = symbol.location
                                if loc.range and (loc.uri ~= uri or #documents == 0) then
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
            prompt = "Symbols> ",
            cwd = cwd,
            previewer = "builtin",
            actions = { ["enter"] = fzf.actions.file_edit },
            fzf_opts = { ["--no-sort"] = true },
            winopts = { on_close = function() if cancel then cancel() end end },
        })
    end

    if not supports("textDocument/documentSymbol") then return open_picker({}) end
    vim.lsp.buf_request_all(buf, "textDocument/documentSymbol", { textDocument = { uri = uri } }, function(responses)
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
