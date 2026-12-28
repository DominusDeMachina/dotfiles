local M = {}

-- Скрыть панель, оставив хотя бы одно окно во вкладке.
local function hide(win)
    if vim.fn.winnr("$") == 1 then
        vim.cmd.enew()
    else
        vim.api.nvim_win_hide(win)
    end
end

-- Повторно использовать буфер, только пока жив его процесс. Видимую панель скрыть.
local function reopen_or_hide(buf, split)
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return false end

    local win = vim.fn.bufwinid(buf)
    if win ~= -1 then
        hide(win)
        return true
    end

    local job = vim.b[buf].terminal_job_id
    if not job or vim.fn.jobwait({ job }, 0)[1] ~= -1 then return false end

    vim.cmd(split)
    vim.api.nvim_win_set_buf(0, buf)
    vim.cmd.startinsert()
    return true
end

-- Привязать терминал к вкладке, в том числе для задач Maven. Двойной Esc скрывает его.
function M.attach(buf)
    vim.t.terminal_panel_buf = buf
    vim.bo[buf].bufhidden = "hide"
    vim.keymap.set("t", "<Esc><Esc>", M.toggle, { buffer = buf, desc = "Hide terminal panel" })
end

-- Переключать горизонтальную панель высотой в 14 строк и возвращать фокус в терминал.
function M.toggle()
    if reopen_or_hide(vim.t.terminal_panel_buf, "botright 14split") then return end
    vim.cmd("botright 14split | terminal")
    M.attach(vim.api.nvim_get_current_buf())
    vim.cmd.startinsert()
end

-- Идентификатор панели учитывает вкладку, программу и проект. Размер зависит от высоты экрана.
function M.toggle_chat(command)
    local context = require("chat_context")
    local root = context.root()
    local slot = "chat_" .. command .. "_" .. vim.fn.sha256(root)
    local height = math.max(12, math.floor(vim.o.lines * 0.45))
    if reopen_or_hide(vim.t[slot], "botright " .. height .. "split") then return end
    if vim.fn.executable(command) ~= 1 then
        vim.notify("Command unavailable: " .. command, vim.log.levels.ERROR)
        return
    end

    -- Передать дочернему процессу адрес этого Neovim и номер вкладки для чтения контекста.
    local env = { NVIM_CHAT_SERVER = vim.v.servername, NVIM_CHAT_TAB = tostring(vim.api.nvim_get_current_tabpage()) }
    vim.cmd("botright " .. height .. "new")
    local buf = vim.api.nvim_get_current_buf()
    if vim.fn.jobstart({ command }, { term = true, cwd = root, env = env }) <= 0 then
        vim.cmd.close()
        vim.notify("Could not start " .. command, vim.log.levels.ERROR)
        return
    end
    vim.t[slot] = buf
    vim.b[buf].chat_project = root
    vim.bo[buf].bufhidden = "hide"
    -- F6 скрывает чат из Terminal и Normal без завершения процесса.
    vim.keymap.set({ "n", "t" }, "<F6>", function()
        hide(vim.api.nvim_get_current_win())
    end, { buffer = buf, desc = "Hide chat panel" })
    vim.cmd.startinsert()
end

return M
