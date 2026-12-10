# llvm drops the last value of a switch over a u3 with an else prong: its bitmap misses entries
# and nothing checks the range. fails on a release build's ir (zig build ir) holding one
{ past[NR % 8] = $0 }
/switch\.cast[0-9]* = zext (nneg )?i[1-7] / {
    line = $0
    sub(/nneg /, "")
    sub(/, !dbg.*/, "")
    bits = substr($4, 2)
    width = substr($7, 2)
    sub(/,.*/, "", width)
    getline
    sub(/, !dbg.*/, "")
    past[NR % 8] = $0
    entry = $NF
    sub(/,.*/, "", entry)
    if ($0 ~ / shl /) entry = 2 ^ $NF
    checked = 0
    for (i in past) if (past[i] ~ ("icmp u(lt|gt|le|ge) i" bits " ")) checked = 1
    if (width < entry * 2 ^ bits && !checked) { print FILENAME ": " line; bad = 1 }
}
END { exit bad }
