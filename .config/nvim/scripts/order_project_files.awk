BEGIN { prefix = ENVIRON["LOCAL_PREFIX"] }

{
    sub(/^\.\//, "")
    if (prefix == "" || index($0, prefix) == 1) {
        if (index(substr($0, length(prefix) + 1), "/") == 0) print
        else nested[++n] = $0
    } else {
        other[++m] = $0
    }
}

END {
    for (i = 1; i <= n; i++) print nested[i]
    for (i = 1; i <= m; i++) print other[i]
}
