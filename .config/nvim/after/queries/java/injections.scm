; extends
; Дополнить штатные правила Java. Первый аргумент JDBC может содержать
; строку или конкатенацию. Директива из treesitter.lua собирает фрагменты SQL.

((method_invocation
  name: (identifier) @_method
  arguments: (argument_list
    .
    [(string_literal) (binary_expression) (parenthesized_expression)] @injection.content))
  (#any-of? @_method "execute" "executeQuery" "executeUpdate" "executeLargeUpdate"
                     "addBatch" "prepareStatement" "prepareCall" "nativeSQL")
  (#jdbc-fragments! @injection.content)
  (#set! injection.language "sql"))
