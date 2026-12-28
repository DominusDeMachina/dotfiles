local api = vim.api
local group = api.nvim_create_augroup("ConfiguredTreesitter", { clear = true })

-- TSUpdate заново создаёт реестр парсеров. Зарегистрировать локальную грамматику
-- JaCaMo каждый раз, чтобы :TSInstall и :TSUpdate находили исходник и запросы.
api.nvim_create_autocmd("User", {
    group = group,
    pattern = "TSUpdate",
    desc = "Register the local JaCaMo grammar",
    callback = function()
        require("nvim-treesitter.parsers").jacamo = {
            install_info = {
                path = vim.fn.stdpath("config") .. "/tree-sitter-jacamo",
                queries = "queries",
                generate = true,
                generate_from_json = false,
            },
        }
    end,
})

-- Парсеры исходного кода, данных и многоагентных систем. SQL используется
-- внутри Java, DTD нужен XML. Общие запросы для JSX и HTML идут без парсеров.
local parsers = {
    "typescript", "tsx", "javascript", "json", "python", "bash", "rust",
    "html", "css", "dockerfile", "go", "swift", "kotlin",
    "sparql", "turtle", "xml", "dtd", "java", "sql", "jason", "jacamo",
}
local shared_queries = { "ecma", "jsx", "html_tags" }

-- Не загружать установщик и реестр всех языков при обычном запуске.
-- Если осталась только библиотека или только запросы, плагин считает язык
-- установленным. В таком случае нужно явно восстановить неполную установку.
local function install_missing()
    local site = vim.fn.stdpath("data") .. "/site/"
    local missing, repair = {}, false
    for _, lang in ipairs(parsers) do
        local parser = vim.uv.fs_stat(site .. "parser/" .. lang .. ".so")
        local queries = vim.uv.fs_stat(site .. "queries/" .. lang)
        if not parser or not queries then
            missing[#missing + 1] = lang
            if parser or queries then repair = true end
        end
    end
    for _, lang in ipairs(shared_queries) do
        if not vim.uv.fs_stat(site .. "queries/" .. lang) then
            missing[#missing + 1] = lang
            repair = true
        end
    end
    if #missing == 0 then return end
    -- vim.pack запускает plugin/ после init.lua. Для первой установки Jason
    -- нужно зарегистрировать раньше, чем установщик отправит событие TSUpdate.
    require("jason.treesitter").register()
    return require("nvim-treesitter").install(missing, { force = repair })
end

-- Пройти только по литералам, скобкам и конкатенациям. Пропуская выражения
-- Java между строками, сохраняем исходный порядок фрагментов одного SQL-запроса.
local function collect_fragments(node, fragments)
    local kind = node:type()
    if kind == "string_fragment" or kind == "multiline_string_fragment" then
        fragments[#fragments + 1] = node
    elseif kind == "string_literal" or kind == "parenthesized_expression" or kind == "binary_expression" then
        for child in node:iter_children() do
            if child:named() then collect_fragments(child, fragments) end
        end
    end
end

-- Запрос after/queries/java/injections.scm передаёт сюда первый аргумент JDBC.
-- У каждого вызова должно быть собственное дерево SQL.
vim.treesitter.query.add_directive("jdbc-fragments!", function(match, _, _, directive)
    local id = directive[2]
    local fragments = {}
    collect_fragments(match[id][1], fragments)
    match[id] = fragments
end, { force = true })

-- Варианты сериализации RDF используют общие грамматики Turtle и XML.
vim.treesitter.language.register("turtle", "ntriples")
vim.treesitter.language.register("xml", { "owl", "owlxml", "rdfxml" })
local installation = install_missing()

-- После установки буфер может быть закрыт или уже иметь другой тип файла.
-- Не создавать второй экземпляр подсветки, если её запустил ftplugin.
local function highlight(buf, ft)
    if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].filetype ~= ft then return end
    local lang = vim.treesitter.language.get_lang(ft)
    local active = vim.treesitter.highlighter.active[buf]
    if active and active.tree:lang() == lang then return end
    if lang and vim.treesitter.language.add(lang) then vim.treesitter.start(buf, lang) end
end

-- Запускать подсветку после ftplugin. Ожидание нужно только при установке.
api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = {
        "typescript", "typescriptreact", "javascript", "javascriptreact", "json", "python",
        "sh", "bash", "rust", "html", "css", "dockerfile", "go",
        "swift", "kotlin", "java", "xml", "sparql", "turtle", "ntriples", "owl", "owlxml", "rdfxml", "jason", "jacamo",
    },
    desc = "Enable Tree-sitter highlighting",
    callback = function(event)
        -- Сохранить привязку к исходному буферу до следующего прохода цикла событий.
        local function start() highlight(event.buf, event.match) end
        if installation then installation:await(vim.schedule_wrap(start)) else vim.schedule(start) end
    end,
})

-- Обновлять установленные парсеры вместе с пакетом nvim-treesitter.
api.nvim_create_autocmd("PackChanged", {
    group = group,
    desc = "Update parsers when nvim-treesitter is updated",
    callback = function(event)
        if event.data.spec.name == "nvim-treesitter" and event.data.kind == "update" then
            vim.cmd.TSUpdate()
        end
    end,
})
