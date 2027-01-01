#!/bin/sh
# Compare a read by name with a read of the whole tree on this Mac, without a
# guest. After gmake, from the repository root:
#   tools/stored-names/host.sh            the cases, damage and every program
#   tools/stored-names/host.sh mutants    the same cases with planted bugs
# Works in _build/stored-names.
set -e
here=$PWD/tools/stored-names work=$PWD/_build/stored-names
mkdir -p $work
LIB="lib/sha256.c lib/kv.c lib/kv_memory.c lib/kvt.c lib/schema.c lib/civil.c"

# copy DIR: this tree's compiler with the counters.
copy() {
    rm -rf $work/$1
    mkdir -p $work/$1
    cp -R lang lib apps $work/$1/
    python3 $here/count.py $work/$1
}
# compile DIR SOURCE OUT FLAGS
compile() {
    (cd $work/$1 && xcrun clang -std=c11 -g $4 -DNAMED -Wno-unused-function -Wno-deprecated-declarations -I. \
        -march=armv8.2-a+crypto $here/$2 $(ls lang/*.c | grep -v lang/main.c) $LIB -o $work/$3)
}
# parts PROGRAM PREFIX: the ten parts of cases.c at once.
parts() {
    for i in 0 1 2 3 4 5 6 7 8 9; do $work/$1 $i > $work/$2.$i 2>&1 & done
    wait
}

if [ "$1" = mutants ]; then
    # mutant N OLD NEW: one change to lang/share.c, and how many cases see it.
    mutant() {
        copy mut$1
        python3 - $work/mut$1/lang/share.c "$2" "$3" <<'P'
import sys
path, old, new = sys.argv[1:]
text = open(path).read()
assert text.count(old) == 1, old
open(path, "w").write(text.replace(old, new))
P
        compile mut$1 cases.c mutant$1 -O1
        parts mutant$1 mutant$1.txt
        echo "mutant $1: $(cat $work/mutant$1.txt.* | grep -c 'WRONG\|DIFFER ') cases differ, 3 without a bug"
    }
    mutant 1 "if (memcmp(e->source, it.hash, 32))" "if (0)" &
    mutant 2 "if (!g->partial || g->walk->disagrees)" "if (1)" &
    mutant 3 "            for (uint32_t k = placed; k < count; k++) {" \
        "            for (uint32_t k = count; k-- > placed;) { it.name = (const uint8_t*)m->text + m->e[list[k]].name, it.name_len = m->e[list[k]].name_len;" &
    # Equivalent: a tree this lets through fails when its hashes are made again.
    mutant 4 "        if (placed != count)
            return disagree(g);" "" &
    wait
    exit
fi

copy count
compile count cases.c cases -O1 &
compile count cases.c cases-san "-O1 -fsanitize=address,undefined" &
compile count probe.c probe -O1 &
wait
parts cases cases.txt
cat $work/cases.txt.* > $work/cases.txt
parts cases-san cases-san.txt
if grep -l "ERROR: AddressSanitizer\|runtime error" $work/cases-san.txt.*; then exit 1; fi

# The committed src/ as a stored graph. Its import is not timed here.
lang=$PWD/_build/lang
rm -rf $work/tree $work/tree.store
mkdir $work/tree
git archive HEAD src | tar x -C $work/tree
(cd $work && $lang graph tree.store open main w && $lang graph tree.store import w tree/src \
    && $lang graph tree.store commit w first) > /dev/null
$lang mains $work/tree/src > $work/mains.txt
for i in 0 1 2 3; do
    awk -v i=$i 'NR % 4 == i' $work/mains.txt | $work/probe $work/tree.store main quick > $work/quick.$i 2>&1 &
done
wait
cat $work/quick.? > $work/quick.txt
# The counts of the four programs, one process each.
for name in tests.hello.main sketch.main sys.home.main sys.home.session; do
    echo $name | $work/probe $work/tree.store main all > $work/counts.$name 2>&1 &
done
wait
cat $work/counts.* | grep -v "^same" > $work/counts.txt
cat $work/quick.txt $work/counts.txt
echo "cases that differ:"
grep DIFFER $work/cases.txt || echo none
