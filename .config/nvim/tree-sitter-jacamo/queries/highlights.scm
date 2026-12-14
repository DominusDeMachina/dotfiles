(comment) @comment @spell
(identifier) @variable
["mas" "agent" "workspace" "artifact" "organisation" "institution"
 "group" "scheme" "node"] @keyword.type
["uses" "package"] @keyword.import
["in" "running" "debug"] @keyword
(source_file name: (identifier) @module)
(workspace name: (identifier) @module)
(organisation name: (identifier) @module)
(institution name: (identifier) @module)
(artifact class: (identifier) @type)
(group type: (identifier) @type)
(scheme type: (identifier) @type)
(literal name: (identifier) @function.call (arguments))
(key) @property
(namespace) @module
[(filename) (path) (ip)] @string.special.path
(string) @string
(escape) @string.escape
(number) @number
(boolean) @boolean
["@" "~" "*" "|"] @operator
["{" "}" "(" ")" "[" "]"] @punctuation.bracket
[":" ","] @punctuation.delimiter
