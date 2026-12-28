; Базовые стили комментариев и имён. Более точные правила идут ниже.
(comment) @comment @spell
(identifier) @variable
; Отделить объявления сущностей от импортов и служебных слов.
["mas" "agent" "workspace" "artifact" "organisation" "institution"
 "group" "scheme" "node"] @keyword.type
["uses" "package"] @keyword.import
["in" "running" "debug"] @keyword
; Для имён проекта и контейнеров использовать цвет модуля.
(source_file name: (identifier) @module)
(workspace name: (identifier) @module)
(organisation name: (identifier) @module)
(institution name: (identifier) @module)
; Классы и типы отличать от вызовов и параметров.
(artifact class: (identifier) @type)
(group type: (identifier) @type)
(scheme type: (identifier) @type)
(literal name: (identifier) @function.call (arguments))
(key) @property
(namespace) @module
; Для путей, строк, чисел и логических значений использовать разные группы.
[(filename) (path) (ip)] @string.special.path
(string) @string
(escape) @string.escape
(number) @number
(boolean) @boolean
; Операторы, парные скобки и разделители.
["@" "~" "*" "|"] @operator
["{" "}" "(" ")" "[" "]"] @punctuation.bracket
[":" ","] @punctuation.delimiter
