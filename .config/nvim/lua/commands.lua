-- Разрешить короткую запись owner/repo наряду с полным адресом репозитория.
local function plugin_url(source)
    if source:match("^[%w-]+/[%w._-]+$") then
        return "https://github.com/" .. source
    end
    return source
end

-- Установить и подключить все перечисленные пакеты в текущем сеансе.
vim.api.nvim_create_user_command("PackAdd", function(opts)
    vim.pack.add(vim.tbl_map(plugin_url, opts.fargs))
end, { nargs = "+", desc = "Add plugins by URL or GitHub owner/repo" })

-- Удалить пакеты по именам через встроенный менеджер с его подтверждением.
vim.api.nvim_create_user_command("PackDel", function(opts)
    vim.pack.del(opts.fargs)
end, { nargs = "+", desc = "Delete plugins by name" })

-- Без аргументов проверить обновления всех плагинов, иначе только выбранных.
vim.api.nvim_create_user_command("PackUpdate", function(opts)
    vim.pack.update(#opts.fargs > 0 and opts.fargs or nil)
end, { nargs = "*", desc = "Update all plugins or only the named ones" })

-- Сравнить lock-файл с активными пакетами без опроса Git. Альтернативный
-- Java-клиент обычно попадает в этот список, его можно оставить установленным.
vim.api.nvim_create_user_command("PackCheck", function()
    local inactive = {}
    for _, plugin in ipairs(vim.pack.get(nil, { info = false })) do
        if not plugin.active then
            table.insert(inactive, plugin.spec.name)
        end
    end
    if #inactive == 0 then
        vim.notify("No inactive plugins found", vim.log.levels.INFO)
    else
        table.sort(inactive)
        vim.notify("Inactive plugins: " .. table.concat(inactive, ", "), vim.log.levels.INFO)
    end
end, { desc = "List plugins inactive in this session" })
