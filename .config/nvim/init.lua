-- .luarc.json задаёт для этого конфига LuaJIT и библиотеку API из $VIMRUNTIME/lua.
-- Это настройки анализатора Lua, сам редактор читает только модули ниже.

-- Кэшировать скомпилированный Lua-код. При изменении файла Neovim обновит кэш сам.
vim.loader.enable()

-- Встроенный интерфейс Neovim 0.13 выводит сообщения и командную строку поверх текста.
require("vim._core.ui2").enable({})

-- Сначала задать параметры и <Leader>, чтобы плагины увидели правильные клавиши.
require("options")
require("keymaps")
require("chat_context")

-- Команды управления пакетами и общий список плагинов с настройками mini.nvim.
require("commands")
require("pack")

-- Сначала общие правила проверок и LSP, затем расширения для конкретных языков.
require("linters")
require("language_servers")
require("hermes")
require("debugging")
require("java_maven")
require("agent_ontology")
require("protege").setup()
require("treesitter")

-- Применить тему после регистрации всех обработчиков ColorScheme.
vim.cmd.colorscheme("catppuccin")
