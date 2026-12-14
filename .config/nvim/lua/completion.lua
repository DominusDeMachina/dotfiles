local M = {}
local ontology = require("ontology_completion")
local completion = require("mini.completion")
local snippets = require("mini.snippets")

local function snippet_or_tab(direction, key)
    local session = snippets.session.get()
    if session and session.buf_id == vim.api.nvim_get_current_buf() then
        snippets.session.jump(direction == 1 and "next" or "prev")
        return ""
    end
    if vim.snippet.active({ direction = direction }) then
        return vim.keycode(("<Cmd>lua vim.snippet.jump(%d)<CR>"):format(direction))
    end
    return vim.keycode(key)
end

local function setup_copilot()
    vim.g.copilot_no_maps = true
    vim.g.copilot_command = "copilot-language-server"
    vim.g.copilot_lsp_settings = { telemetry = { telemetryLevel = "off" } }
    vim.g.copilot_hide_during_completion = false
    vim.g.copilot_idle_delay = 180
    vim.pack.add({ "https://github.com/github/copilot.vim" })
    vim.api.nvim_create_user_command("LspCopilotSignIn", "Copilot setup", {})
    vim.api.nvim_create_user_command("LspCopilotSignOut", "Copilot signout", {})

    -- Discard the previous request and its preview together when the context changes.
    vim.api.nvim_create_autocmd({ "CursorMovedI", "TextChangedP" }, {
        group = vim.api.nvim_create_augroup("CopilotPreview", { clear = true }),
        callback = function()
            vim.fn["copilot#Dismiss"]()
            vim.fn["copilot#Schedule"]()
        end,
    })

    vim.keymap.set("i", "<Tab>", function()
        local keys = vim.fn["copilot#Accept"]("")
        if keys == "" then return snippet_or_tab(1, "<Tab>") end
        completion.stop({ "completion" })
        if vim.fn.pumvisible() == 1 then
            local selected = vim.fn.complete_info({ "selected" }).selected
            return vim.keycode(selected == -1 and "<C-e>" or "<C-y>") .. keys
        end
        return keys
    end, { expr = true, replace_keycodes = false, silent = true, desc = "Accept Copilot suggestion or Tab" })

    vim.keymap.set("i", "<S-Tab>", function()
        if vim.fn["copilot#GetDisplayedSuggestion"]().text == "" then
            return snippet_or_tab(-1, "<S-Tab>")
        end
        return vim.fn["copilot#Next"]()
    end, { expr = true, replace_keycodes = false, silent = true, desc = "Next Copilot suggestion or Shift-Tab" })
end

local function append_buffer_words(items, base, seen)
    if base == "" or vim.fn.match(base, [[^\k\+$]]) < 0 then
        return
    end
    local pattern = [[\c\<\V]] .. vim.fn.escape(base, [[\]]) .. [[\m\k*]]
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buflisted and vim.bo[buf].buftype == "" then
            for _, match in ipairs(vim.fn.matchbufline(buf, pattern, 1, "$")) do
                local word = match.text
                if word ~= base and not seen[word] then
                    seen[word] = true
                    table.insert(items, {
                        label = word,
                        kind = vim.lsp.protocol.CompletionItemKind.Text,
                        labelDetails = { description = "Buffer" },
                    })
                end
            end
        end
    end
end

function M.setup(snippet_client)
    setup_copilot()
    ontology.setup()
    completion.setup({
        lsp_completion = {
            process_items = function(items, base)
                local result, snippets, seen = {}, {}, {}
                for _, item in ipairs(completion.default_process_items(items, base)) do
                    if item.client_id == snippet_client then
                        table.insert(snippets, item)
                    else
                        seen[item.filterText or vim.trim(item.label)] = true
                        table.insert(result, item)
                    end
                end
                ontology.append(result, base, seen)
                append_buffer_words(result, base, seen)
                return vim.list_extend(result, snippets)
            end,
        },
    })
end

return M
