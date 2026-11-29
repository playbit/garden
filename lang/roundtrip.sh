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
graph a.store export main "$OUT/export"

list "$TREE" >"$OUT/tree.list"
list "$OUT/export" >"$OUT/export.list"
cmp -s "$OUT/tree.list" "$OUT/export.list" || fail "the export's files are not $TREE's: diff $OUT/tree.list $OUT/export.list"
while read -r f; do
  cmp -s "$TREE/$f" "$OUT/export/$f" || fail "the export's $f is not $TREE's: diff $TREE/$f $OUT/export/$f"
done <"$OUT/tree.list"

graph b.store open main mirror >/dev/null
again=$(graph b.store import mirror "$OUT/export")
[ "$root" = "$again" ] || fail "the export imported is the root $again, where $TREE is $root"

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
