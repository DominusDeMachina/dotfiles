# Префикс передаётся через окружение, чтобы awk не преобразовал обратные косые черты в путях.
BEGIN { prefix = ENVIRON["LOCAL_PREFIX"]; start = length(prefix) + 1 }

# Сразу вывести файлы текущего каталога. Остальные распределить за один проход.
{
    sub(/^\.\//, "")
    if (prefix == "" || index($0, prefix) == 1) {
        if (index(substr($0, start), "/") == 0) print
        else nested[++n] = $0
    } else {
        other[++m] = $0
    }
}

# Сначала вывести вложенные файлы, затем остальной проект в исходном порядке.
END {
    for (i = 1; i <= n; i++) print nested[i]
    for (i = 1; i <= m; i++) print other[i]
}
