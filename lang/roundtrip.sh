#!/bin/sh
# lang/roundtrip.sh <tree>: acceptance 1 of docs/source.md 12, the mirror's
# round trip, which the Makefile runs on src/ in every build and which fails
# the build when it does not hold. The tree is imported into an empty graph
# and committed, the commit exported; every ".g" file of the export must be
# byte for byte the tree's, and the two lists of them the same; and the
# export imported into a second empty graph must give the same root.
# The stores and the export are under _build/roundtrip/, made again on
# every run.
set -eu
cd "$(dirname "$0")/.."
lang=_build/lang
TREE=${1:?lang/roundtrip.sh: the tree, src}
OUT=${GARDEN_BUILD:-_build}/roundtrip
rm -rf "$OUT"
mkdir -p "$OUT"

fail() {
  echo "lang/roundtrip.sh: $1" >&2
  exit 1
}

graph() { # <store> <operation> [arguments]: what the operation printed
  store=$1
  shift
  "$lang" graph "$OUT/$store" "$@" || fail "lang graph $OUT/$store $*: status $?"
}

# The .g files of a directory, as lang/dir.c reads them: no name that begins
# with ".".
list() {
  (cd "$1" && find . -name '.?*' -prune -o -name '*.g' -type f -print | sort)
}

graph a.store open main mirror >/dev/null
root=$(graph a.store import mirror "$TREE")
graph a.store commit mirror "the import of $TREE" >/dev/null
# Reuse the committed mirror to check the complete app index against a scan.
"$lang" apps "$TREE" >"$OUT/apps.scan"
graph a.store apps main >"$OUT/apps.index"
diff -u "$OUT/apps.scan" "$OUT/apps.index" || fail "the committed app index differs from the source scan"
if [ "$TREE" = src ]; then
  hash=$("$lang" hash "$TREE" tests.clicker.main | cut -d ' ' -f 2)
  grep -qxF "tests.clicker.APP $hash Clicker -- Twelve rects that turn on and off at a click" "$OUT/apps.index" ||
    fail "Clicker's index entry differs from its program and metadata"
  if grep -q '^tests\.hello\.' "$OUT/apps.index"; then
    fail "tests.hello has no App"
  fi
fi
graph a.store export main "$OUT/export" --source

list "$TREE" >"$OUT/tree.list"
list "$OUT/export" >"$OUT/export.list"
cmp -s "$OUT/tree.list" "$OUT/export.list" || fail "the export's files are not $TREE's: diff $OUT/tree.list $OUT/export.list"
while read -r f; do
  cmp -s "$TREE/$f" "$OUT/export/$f" || fail "the export's $f is not $TREE's: diff $TREE/$f $OUT/export/$f"
done <"$OUT/tree.list"

graph b.store open main mirror >/dev/null
again=$(graph b.store import mirror "$OUT/export")
[ "$root" = "$again" ] || fail "the export imported is the root $again, where $TREE is $root"

# Divergent builds of a C leaf have a normal merge session. The exported
# conflict keeps our bytes, and importing a selected digest resolves it.
mkdir -p "$OUT/leaves/c"
leaf="$OUT/leaves/c/tool.binary.g"
printf '%064d\n' 1 > "$leaf"
graph leaves.store open main w >/dev/null
graph leaves.store import w "$OUT/leaves" >/dev/null
graph leaves.store commit w base >/dev/null
status=0
"$lang" graph "$OUT/leaves.store" hash main c.tool. >/dev/null 2>&1 || status=$?
[ "$status" = 2 ] || fail "binary hash accepted an empty final name"

# A second C source claiming the name cannot change an installed binary
# or its mirror leaf, through either publisher entry point.
publisher=$PWD/tools/c-entries.py
mkdir -p "$OUT/publisher"
(
  cd "$OUT/publisher"
  mkdir -p src apps tests
  touch apps/tool.c
  echo original > built
  python3 "$publisher" --one stamp built apps/tool.bin
  cp src/c/tool.binary.g saved
  touch tests/tool.c
  echo other > tests/tool.bin
  cp tests/tool.bin built
  if python3 "$publisher" --one stamp built apps/tool.bin 2>/dev/null ||
     python3 "$publisher" stamp tests/tool.bin apps/tool.bin 2>/dev/null; then
    fail "two C programs published the same name"
  fi
  [ "$(cat apps/tool.bin)" = original ] && cmp saved src/c/tool.binary.g ||
    fail "refused C publisher changed the binary or its leaf"
  mv tests/tool.c tests/Tool.c
  mv tests/tool.bin tests/Tool.bin
  if python3 "$publisher" --one stamp built apps/tool.bin 2>/dev/null ||
     python3 "$publisher" stamp apps/tool.bin tests/Tool.bin 2>/dev/null; then
    fail "C publisher accepted a case-only collision"
  fi
  [ "$(cat apps/tool.bin)" = original ] && cmp saved src/c/tool.binary.g ||
    fail "case-only collision changed the binary or its leaf"
  rm tests/Tool.c tests/Tool.bin
  for mode in one full; do
    mv src/c/tool.binary.g src/c/tool.BINARY.G
    if [ "$mode" = one ]; then
      cp apps/tool.bin built
      python3 "$publisher" --one stamp built apps/tool.bin
    else
      python3 "$publisher" stamp apps/tool.bin
    fi
    [ "$(find src/c -name tool.binary.g)" = src/c/tool.binary.g ] ||
      fail "$mode publisher left an unimportable suffix"
  done
)
graph published.store open main mirror >/dev/null
graph published.store import mirror "$OUT/publisher/src" >/dev/null
graph published.store hash mirror c.tool | grep -q "$(cat "$OUT/publisher/saved")" ||
  fail "graph did not import the published C digest"
graph leaves.store merge other main >/dev/null
printf '%064d\n' 2 > "$leaf"
graph leaves.store import w "$OUT/leaves" >/dev/null
graph leaves.store commit w ours >/dev/null
graph leaves.store open other v >/dev/null
printf '%064d\n' 3 > "$leaf"
graph leaves.store import v "$OUT/leaves" >/dev/null
graph leaves.store commit v theirs >/dev/null
status=0
"$lang" graph "$OUT/leaves.store" merge main other resolve >"$OUT/conflict" || status=$?
[ "$status" = 3 ] && grep -q '^both binary c.tool ' "$OUT/conflict" || fail "missing binary conflict"
graph leaves.store export resolve "$OUT/resolve" --source
[ "$(cat "$OUT/resolve/c/tool.binary.g")" = "$(printf '%064d' 2)" ] || fail "merge lost our leaf"
cp "$leaf" "$OUT/resolve/c/tool.binary.g"
graph leaves.store import resolve "$OUT/resolve" >/dev/null
graph leaves.store commit resolve selected >/dev/null
graph leaves.store hash main c.tool | grep -q "$(printf '%064d' 3)" || fail "leaf not resolved"

# A port and a concurrent C rebuild change the same full name. Both
# merge directions keep their own representation until the author resolves it.
graph leaves.store merge port main >/dev/null
graph leaves.store open port porting >/dev/null
mkdir -p "$OUT/port"
echo 'fn tool = {}' > "$OUT/port/c.g"
graph leaves.store import porting "$OUT/port" >/dev/null
graph leaves.store commit porting port >/dev/null
printf '%064d\n' 4 > "$leaf"
graph leaves.store open main rebuild >/dev/null
graph leaves.store import rebuild "$OUT/leaves" >/dev/null
graph leaves.store commit rebuild rebuilt >/dev/null
for ours in main port; do
  theirs=main
  [ "$ours" = main ] && theirs=port
  status=0
  "$lang" graph "$OUT/leaves.store" merge "$ours" "$theirs" "m-$ours" >"$OUT/conflict" || status=$?
  [ "$status" = 3 ] || fail "C-to-G conflict did not create a session on $ours"
  graph leaves.store conflicts "m-$ours" >"$OUT/names"
  [ "$(wc -l < "$OUT/names" | tr -d ' ')" = 1 ] && grep -q '^both .*c.tool ' "$OUT/names" || fail "expected one conflict at c.tool"
  graph leaves.store export "m-$ours" "$OUT/$ours-result" --source
  if [ "$ours" = main ]; then
    cmp "$leaf" "$OUT/main-result/c/tool.binary.g"
    [ ! -e "$OUT/main-result/c.g" ] || fail "also took the port"
  else
    [ ! -e "$OUT/port-result/c/tool.binary.g" ] || fail "also took the binary"
    graph leaves.store show m-port c.tool | grep -q 'fn tool' || fail "lost the port"
  fi
done
for ours in main port; do
  graph leaves.store import "m-$ours" "$OUT/$ours-result" >/dev/null
  graph leaves.store commit "m-$ours" resolved >/dev/null
done

# A directory with no .g descendants disappears from the export. Creating
# one must leave both the imported root and the resolution of foo unchanged.
mkdir -p "$OUT/shadow"
echo 'fn value -> int = 1' >"$OUT/shadow/foo.g"
echo 'fn main = exit (foo.value ())' >"$OUT/shadow/outer.g"
graph a.store open main shadow >/dev/null
plain=$(graph a.store import shadow "$OUT/shadow")
mkdir -p "$OUT/shadow/outer/foo/empty"
shadow=$(graph a.store import shadow "$OUT/shadow")
[ "$plain" = "$shadow" ] || fail "an empty directory changed the imported root"
from_dir=$("$lang" hash "$OUT/shadow" outer.main)
from_graph=$(graph a.store hash shadow outer.main)
[ "$(echo "$from_dir" | cut -d ' ' -f 2)" = "$(echo "$from_graph" | cut -d ' ' -f 2)" ] ||
  fail "the directory and graph disagree on the code hash of outer.main"

# A real source file under the same directory keeps its namespace and ancestors.
echo 'fn inner -> int = 2' >"$OUT/shadow/outer/foo/empty/leaf.g"
echo 'fn main = exit (foo.empty.leaf.inner ())' >"$OUT/shadow/outer.g"
graph a.store import shadow "$OUT/shadow" >/dev/null
"$lang" check "$OUT/shadow" outer.main >/dev/null
graph a.store check shadow >/dev/null

# Two surface spellings of the same definition have one text, code and bound
# source identity. Compare complete trees and exercise an edit in the graph.
uses=$OUT/uses
mkdir -p "$uses/lib"
cp lang/test/tree_use/lib/fs.g "$uses/lib/fs.g"
cp lang/test/tree_use/plain.g "$uses/app.g"
mkdir -p "$uses/lib/fs"
cp lang/test/tree_use/lib/fs/extra.g "$uses/lib/fs/extra.g"
printf '%064d\n' 7 >"$uses/lib/fs/tool.binary.g"
graph a.store open main uses >/dev/null
root=$(graph a.store import uses "$uses")
hash=$(graph a.store hash uses app.calc)
directory_hash=$("$lang" hash "$uses" app.calc)
"$lang" fmt "$uses" app.calc >"$OUT/projected"
grep -qx '  use lib.fs' "$OUT/projected" || fail "fmt missed the repeated namespace"
graph a.store export uses "$OUT/short"
cmp "$OUT/projected" "$OUT/short/app.g"
for columns in 20 100 400; do
  graph a.store show uses app.calc "$columns" >"$OUT/show"
  "$lang" show "$uses" app.calc "$columns" | cmp - "$OUT/show"
  grep -qx '  use lib.fs' "$OUT/show" || fail "show changed aliases at $columns columns"
done
cp "$OUT/projected" "$uses/app.g"
[ "$("$lang" hash "$uses" app.calc)" = "$directory_hash" ] || fail "short spelling changed text or code hash"
[ "$(graph a.store import uses "$uses")" = "$root" ] || fail "short spelling changed the root"
[ "$(graph a.store hash uses app.calc)" = "$hash" ] || fail "short spelling changed the source or code hash"
echo 'fn calc -> int = { use lib.fs; fs.scale 2 }' | graph a.store put uses app >/dev/null
graph a.store export uses "$OUT/short"
grep -qx 'fn calc -> int = { lib.fs.scale 2 }' "$OUT/short/app.g" || fail "single reference kept its alias"

# Losing a directive must leave an unresolved aliased path editable, even if a
# namespace with the same short name is introduced later.
echo 'fn calc = { use lib.fs; fs.absent.value (); fs.deep.Missing }' | graph a.store put uses app >/dev/null
echo 'fn value -> int = 1' | graph a.store put uses app.fs.absent >/dev/null
graph a.store export uses "$OUT/short"
grep -Fqx '  @lib.fs.absent.value ()' "$OUT/short/app.g" || fail "lost missing lower path"
grep -Fqx '  @lib.fs.deep.Missing' "$OUT/short/app.g" || fail "lost missing upper path"
before=$(graph a.store list uses app)
if echo 'fn calc = { use unknown.ns; ns.work () }' | "$lang" graph "$OUT/a.store" put uses app 2>"$OUT/error"; then
  fail "accepted an unknown alias target"
fi
grep -q 'Unresolved unknown.ns' "$OUT/error" || fail "missing namespace diagnostic"
[ "$(graph a.store list uses app)" = "$before" ] || fail "failed edit changed the draft"

# Move a file and its directory together. The known prefix of a draft follows
# the subtree, and a refused move leaves its root available for the next edit.
# Relative draft qualifiers keep their original namespace both inside the
# subtree and where its arrival would shadow the qualifier in another caller.
echo 'const HERE int = 1' | graph a.store put uses lib.peer >/dev/null
echo 'fn missing -> int = 2' | graph a.store put uses tools.peer >/dev/null
echo 'fn draft -> int = peer.missing ()' | graph a.store put uses lib.fs >/dev/null
echo 'const HERE int = 1' | graph a.store put uses io >/dev/null
echo 'fn waiting -> int = io.scale 2' | graph a.store put uses tools >/dev/null
echo 'fn circle -> lib.fs.Shape = lib.fs.Circle 2' | graph a.store put uses app >/dev/null
before=$(graph a.store move uses lib.fs tools.io)
for dst in app tools.io.child lib.bad-name a.b.c.d.e.f.g.h; do
    if "$lang" graph "$OUT/a.store" move uses tools.io "$dst" >/dev/null 2>&1; then
        fail "accepted namespace move to $dst"
    fi
done
graph a.store export uses "$OUT/short"
[ "$(graph a.store import uses "$OUT/short")" = "$before" ] || fail "namespace move lost its root"
[ ! -e "$OUT/short/lib/fs.g" ] && [ -f "$OUT/short/tools/io/extra.g" ] || fail "incomplete moved subtree"
grep -Fqx 'fn draft -> int = @lib.peer.missing ()' "$OUT/short/tools/io.g" || fail "moved caller captured"
grep -Fqx 'fn waiting -> int = @io.scale 2' "$OUT/short/tools.g" || fail "unmoved caller captured"
cmp "$uses/lib/fs/tool.binary.g" "$OUT/short/tools/io/tool.binary.g"
"$lang" full "$OUT/short" app.circle | grep -Fqx 'fn circle -> @tools.io.Shape = @tools.io.Circle 2' ||
    fail "moved enum or constructor lost its binding"
grep -Fqx '  @tools.io.absent.value ()' "$OUT/short/app.g" || fail "lost moved draft value"
grep -Fqx '  @tools.io.deep.Missing' "$OUT/short/app.g" || fail "lost moved draft type"
graph a.store move uses tools.io lib.fs >/dev/null

# An unresolved suffix may extend beyond the deepest existing namespace.
echo 'const HERE int = 1' | graph a.store put uses a.b.c.d.e.f.g.h >/dev/null
echo 'fn deep = { use a.b.c.d.e.f.g.h; h.unknown.Missing }' | graph a.store put uses app >/dev/null
graph a.store export uses "$OUT/short"
grep -Fq '@a.b.c.d.e.f.g.h.unknown.Missing' "$OUT/short/app.g" || fail "lost deep missing path"
deep=$(graph a.store list uses app)
graph a.store import uses "$OUT/short" >/dev/null
[ "$(graph a.store list uses app)" = "$deep" ] || fail "deep draft changed on reimport"

# A local introduced by an unbraced else reaches the following block.
# Its unused name makes this a draft. Compare the stored definitions across the edit.
"$lang" full lang/test/tree_use app.branch | graph a.store put uses app >/dev/null
before=$(graph a.store list uses app)
graph a.store export uses "$OUT/short"
graph a.store import uses "$OUT/short" >/dev/null
[ "$(graph a.store list uses app)" = "$before" ] || fail "branch binding captured on reimport"

# The session root includes a free heading in a new namespace, even when
# the definition diff is empty.
graph headings.store open main w >/dev/null
echo 'fn seed = { }' | graph headings.store put w app >/dev/null
graph headings.store commit w base >/dev/null
head=$(graph headings.store hash main)
[ "$(graph headings.store hash w)" = "$head" ] || fail "new session root differs from its ref"
printf '%s\n\n' '-- A heading' | graph headings.store put w notes >/dev/null
[ -z "$(graph headings.store diff main w)" ] || fail "heading fixture has a definition diff"
[ "$(graph headings.store hash w)" != "$head" ] || fail "heading missing from session root"

# A unit of the number 0 keeps its value where its shortest name would make
# the two a hexadecimal number: committed, exported and imported again.
zero=lang/test/tree_unitzero
graph zero.store open main zero >/dev/null
root=$(graph zero.store import zero "$zero")
hash=$(graph zero.store hash zero my.bare)
graph zero.store commit zero "the import of $zero" >/dev/null
graph zero.store export main "$OUT/zero"
graph zero.store open main again >/dev/null
[ "$(graph zero.store import again "$OUT/zero")" = "$root" ] || fail "a unit of 0 changed the root"
[ "$(graph zero.store hash again my.bare)" = "$hash" ] || fail "a unit of 0 changed the hashes"

# The full spelling of a pre-keyword identifier survives a stored read and a
# mixed edit in its namespace. The export is legal input with the same root.
echo 'fn `use` `use` int -> int = `use`' | graph a.store put uses old >/dev/null
echo 'fn call -> int = { use lib.fs; fs.scale (`use` 2) }' | graph a.store put uses old >/dev/null
graph a.store export uses "$OUT/short"
grep -Fqx 'fn `use` `use` int -> int = `use`' "$OUT/short/old.g" || fail "lost historical identifier"
"$lang" full "$OUT/short" old.use | grep -Fqx 'fn `use` `use` int -> int = `use`' || fail "historical full projection"
listed=$(graph a.store list uses old | awk '$2 == "fn" && $3 == "use" {print $3}')
[ "$listed" = use ] || fail "graph list quoted its lookup key"
graph a.store show uses "old.$listed" | grep -Fqx 'fn `use` `use` int -> int = `use`' || fail "cannot show the listed name"
original=$(printf '\001fn use use int -> int = use\n' | shasum -a 256 | cut -d ' ' -f 1)
[ "$("$lang" hash "$OUT/short" old.use | cut -d ' ' -f 1)" = "$original" ] || fail "changed historical text hash"
oldhash=$(graph a.store hash uses old.call)
graph a.store import uses "$OUT/short" >/dev/null
[ "$(graph a.store hash uses old.call)" = "$oldhash" ] || fail "changed historical binding on export"

# At the stored text limit, editable backticks must neither exhaust the byte
# budget nor wrap a 99-column line and insert another semicolon token. Twelve
# files share the limit, each definition under a graph object.
source_bytes=$((9216 * 1024))
limit=$OUT/legacy-limit
mkdir -p "$limit/use"
for ns in a b use/yy d e f g h i j k l; do
  awk -v ns="$ns" -v source_bytes="$source_bytes" 'BEGIN {
    fn = "fn `use` `use` int -> int = `use`"
    if (ns == "a") fn = "fn f `use` int -> int = { @`use`.yy.n () + @`use`.yy.n () + @`use`.yy.n () }"
    if (ns == "use/yy") fn = "fn n -> int = 1"
    if (ns == "d") fn = sprintf("fn `use` -> str = { \"%077d\" }", 0)
    pad = source_bytes / 12 + gsub(/`/, "`", fn) - length(fn) - 5
    printf "-- "
    while (pad >= 1024) { printf "%01024d", 0; pad -= 1024 }
    printf "%0*d\n%s\n", pad, 0, fn
  }' >"$limit/$ns.g"
done
graph a.store open main limit >/dev/null
root=$(graph a.store import limit "$limit")
graph a.store export limit "$OUT/legacy-export"
cmp "$limit/d.g" "$OUT/legacy-export/d.g" || fail "quoting a legacy name changed its line breaks"
[ "$(graph a.store import limit "$OUT/legacy-export")" = "$root" ] || fail "legacy limit changed the root"
printf ' ' >>"$limit/a.g"
if "$lang" graph "$OUT/a.store" import limit "$limit" >"$OUT/over" 2>&1; then
  fail "accepted ordinary bytes beyond the source limit"
fi
grep -q "larger than $source_bytes bytes" "$OUT/over" || fail "expected the source limit"

# The shorter directive for two absolute calls would cost one extra token.
# Fill the rest of the token budget with eight ordinary functions, each
# under a graph object.
dense=$OUT/token-limit
mkdir -p "$dense/longnamespace"
echo 'fn `use` longnamespace int -> int = { @longnamespace.fs.n () + @longnamespace.fs.n () }' >"$dense/app.g"
echo 'fn n -> int = 1' >"$dense/longnamespace/fs.g"
# The two files above take 36 tokens, each wrapper 9, each line 2.
tokens=$((2304 * 1024))
lines=$(((tokens - 36 - 8 * 9) / 2))
for ns in b c d e f g h i; do
  awk -v ns="$ns" -v lines="$lines" 'BEGIN {
    print "fn f -> int = {"
    for (i = 0; i < int(lines / 8) + (ns == "b" ? lines % 8 : 0); i++) print "  0"
    print "}"
  }' >"$dense/$ns.g"
done
root=$(graph a.store import limit "$dense")
graph a.store export limit "$OUT/dense-export"
[ "$(graph a.store import limit "$OUT/dense-export")" = "$root" ] || fail "projection exceeded the token limit"
printf -- '--\n' >>"$dense/c.g" # one token more, a comment
if "$lang" graph "$OUT/a.store" import limit "$dense" >"$OUT/over" 2>&1; then
  fail "accepted a token beyond the token limit"
fi
grep -q "more than $tokens tokens" "$OUT/over" || fail "expected the token limit"
