" Резервная подсветка JaCaMo для буферов без активного Tree-sitter.
if exists("b:current_syntax")
  finish
endif

" Дефис входит в ключевые слова вроде focused-by и class-path.
syntax iskeyword @,48-57,_,-
syntax keyword jacamoDeclaration mas agent workspace artifact organisation institution group scheme node
syntax keyword jacamoKeyword uses package running in
syntax keyword jacamoBoolean true false

" Параметры, значения в кавычках, числа и комментарии с проверкой орфографии.
syntax match jacamoOption /\<\k\+\ze\s*:/
syntax match jacamoNumber /\<\d\+\%(\.\d\+\)\?\>/
syntax region jacamoString start=/"/ skip=/\\./ end=/"/ oneline
syntax match jacamoComment +//.*$+ contains=@Spell
syntax region jacamoComment start=+/\*+ end=+\*/+ contains=@Spell

" Наследуем цвета активной темы без переопределения пользовательских групп.
highlight default link jacamoDeclaration Structure
highlight default link jacamoKeyword Keyword
highlight default link jacamoOption Identifier
highlight default link jacamoBoolean Boolean
highlight default link jacamoNumber Number
highlight default link jacamoString String
highlight default link jacamoComment Comment

" Предотвращаем повторную инициализацию в этом буфере.
let b:current_syntax = "jacamo"
