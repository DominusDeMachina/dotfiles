-- В Markdown переходить по ссылке под курсором, пока буфер имеет этот тип.
vim.keymap.set("n", "gd", "<C-]>", { buffer = true, desc = "Follow Markdown link" })

-- При смене типа файла вернуть глобальную команду перехода к определению.
vim.b.undo_ftplugin = (vim.b.undo_ftplugin or "") .. "\nsilent! nunmap <buffer> gd"
