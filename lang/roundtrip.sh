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
LANG=_build/lang
TREE=${1:?lang/roundtrip.sh: the tree, src}
OUT=_build/roundtrip
rm -rf "$OUT"
mkdir -p "$OUT"

fail() {
  echo "lang/roundtrip.sh: $1" >&2
  exit 1
}

graph() { # <store> <operation> [arguments]: what the operation printed
  store=$1
  shift
  "$LANG" graph "$OUT/$store" "$@" || fail "lang graph $OUT/$store $*: status $?"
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
