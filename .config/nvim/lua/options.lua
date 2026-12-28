-- Убрать справочную шапку из встроенного файлового браузера.
vim.g.netrw_banner = 0

-- Текущая строка имеет абсолютный номер, соседние показывают расстояние до неё.
vim.opt.number = true
vim.opt.relativenumber = true

-- Отображать табуляцию шириной в четыре пробела и вводить отступы пробелами.
vim.opt.tabstop = 4
vim.opt.softtabstop = 4
vim.opt.shiftwidth = 4
vim.opt.expandtab = true
vim.opt.smartindent = true

-- Длинные строки прокручивать по горизонтали. Сверху и снизу оставлять контекст.
vim.opt.wrap = false
vim.opt.scrolloff = 10

-- Новые окна открывать снизу и справа, строку состояния оставить общей.
vim.opt.splitbelow = true
vim.opt.splitright = true
vim.opt.laststatus = 3
vim.opt.cmdheight = 0

-- Поиск чувствителен к регистру при вводе заглавных букв. Показывать результат
-- подстановки :s до подтверждения, при необходимости в отдельном окне.
vim.opt.ignorecase = true
vim.opt.smartcase = true
vim.opt.inccommand = "split"

-- Сохранять историю отмен между сеансами в каталоге данных Neovim.
-- При отключённом swap восстановление несохранённого текста после сбоя ограничено.
vim.opt.swapfile = false
vim.opt.backup = false
vim.opt.undodir = vim.fn.stdpath("data") .. "/undodir"
vim.opt.undofile = true

-- Показывать даже один вариант, без предварительного выбора. Нечёткий поиск
-- сохраняет порядок источников, который задаёт completion.lua.
vim.opt.completeopt = "menuone,noselect,fuzzy,nosort"
vim.opt.shortmess:append("c")

-- Использовать системный буфер обмена и считать @ частью пути для команды gf.
vim.opt.clipboard:append("unnamedplus")
vim.opt.isfname:append("@-@")

-- В Insert курсор становится вертикальной чертой. Постоянная колонка знаков
-- предотвращает сдвиг текста при появлении диагностик и изменений Git.
vim.opt.guicursor = "a:block,i:ver25"
vim.opt.termguicolors = true
vim.opt.colorcolumn = "0"
vim.opt.signcolumn = "yes"

-- Знаки слева показывают все уровни диагностики. В конце строки оставлять
-- только ошибки и предупреждения, указывая источник, если их несколько.
vim.diagnostic.config({
    signs = {
        text = {
            [vim.diagnostic.severity.ERROR] = "",
            [vim.diagnostic.severity.WARN] = "",
            [vim.diagnostic.severity.INFO] = "",
            [vim.diagnostic.severity.HINT] = "",
        },
    },
    virtual_text = { severity = { min = vim.diagnostic.severity.WARN }, source = "if_many" },
})

-- Кратко подсветить скопированный фрагмент после команды yank.
vim.api.nvim_create_autocmd("TextYankPost", {
    group = vim.api.nvim_create_augroup("HighlightYank", { clear = true }),
    desc = "Briefly highlight yanked text",
    callback = function()
        vim.hl.hl_op()
    end,
})
