-- Отдельный процесс nvim -l получает от Protégé путь к сохранённой онтологии.
local path = assert(vim.uv.fs_realpath(arg[1]), "Ontology file is missing")
-- Совпадение канонического пути позволяет найти уже открытую копию в Neovim.
local target = vim.fn.stdpath("cache") .. "/protege/" .. vim.fn.sha256(path)
if vim.fn.filereadable(target) == 1 then
    local socket = vim.fn.readfile(target)[1]
    -- Адрес сокета может устареть после закрытия редактора.
    local connected, channel = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
    if connected and channel > 0 then
        local ok, shown = pcall(vim.rpcrequest, channel, "nvim_exec_lua",
            "return require('protege').reveal(...)", { path })
        vim.fn.chanclose(channel)
        if ok and shown then return end
    end
end

-- Если буфер не найден, создаём окно Ghostty. Передаём имя файла отдельным аргументом.
local result = vim.system({
    "/usr/bin/open", "-na", "Ghostty", "--args", "--working-directory=" .. vim.fs.dirname(path),
    "-e", "/bin/zsh", "-ilc", 'exec /opt/homebrew/bin/nvim -- "$1"', "protege", path,
}, { text = true }):wait()
assert(result.code == 0, result.stderr)
