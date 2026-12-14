vim.api.nvim_create_user_command("PackAdd", function(opts)
    local sources = vim.tbl_map(function(source)
        if source:match("^[%w-]+/[%w._-]+$") then
            return "https://github.com/" .. source
        end
        return source
    end, opts.fargs)
    vim.pack.add(sources)
end, { nargs = "+", desc = "Add plugins by URL or GitHub owner/repo" })

vim.api.nvim_create_user_command("PackDel", function(opts)
    vim.pack.del(opts.fargs)
end, { nargs = "+", desc = "Delete plugins by name" })

vim.api.nvim_create_user_command("PackUpdate", function(opts)
    if #opts.fargs == 0 then
        vim.pack.update()
    else
        vim.pack.update(opts.fargs)
    end
end, { nargs = "*", desc = "Update all plugins or only the named ones" })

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
