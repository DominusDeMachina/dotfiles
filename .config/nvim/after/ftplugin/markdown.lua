vim.keymap.set("n", "gd", "<C-]>", { buffer = true, desc = "Follow Markdown link" })
vim.b.undo_ftplugin = (vim.b.undo_ftplugin or "") .. "\nsilent! nunmap <buffer> gd"
