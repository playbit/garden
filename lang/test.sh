#!/bin/sh
# lang/test.sh: the compiler's tests (docs/lang_plan.md 1, "Tests are
# programs"). Run by build.sh after _build/lang is built; a failing test
# fails the build.
#
#   lang/test/<name>.g   a program and, in "-- expect:" comments at its
#                        top, what the compiler must do with it:
#     -- expect: ok      it parses and its rendering is a fixed point
#     -- expect: same    it parses and renders to exactly itself
#     -- expect: <line>  the diagnostic lines, in order, and nothing else
#   docs/lang.md, docs/lang_research.md
#                        every fenced code example (a block with no info
#                        string whose first line begins a definition or a
#                        comment) parses and its rendering is a fixed point
#
# Intermediates go to _build/lang-test/.
set -eu
cd "$(dirname "$0")/.."
LANG=_build/lang
OUT=_build/lang-test
mkdir -p "$OUT"
failed=0
passed=0

fail() { # <test> <message>
  echo "lang/test.sh: $1: $2" >&2
  failed=$((failed + 1))
}

# fixed_point <test> <rendering>: rendering the rendering changes nothing
fixed_point() {
  if ! "$LANG" fmt "$2" > "$2.again" 2> "$2.again.err"; then
    cat "$2.again.err" >&2
    fail "$1" "its rendering does not parse"
  elif ! cmp -s "$2" "$2.again"; then
    diff "$2" "$2.again" >&2 || true
    fail "$1" "its rendering is not a fixed point"
  else
    passed=$((passed + 1))
  fi
}

for file in lang/test/*.g; do
  name="$(basename "$file" .g)"
  expect="$(sed -n 's/^-- expect: //p' "$file")"
  if [ -z "$expect" ]; then
    fail "$name" "no -- expect: line"
    continue
  fi
  status=0
  "$LANG" fmt "$file" > "$OUT/$name.out" 2> "$OUT/$name.err" || status=$?
  case "$expect" in
  ok | same)
    if [ "$status" != 0 ]; then
      cat "$OUT/$name.err" >&2
      fail "$name" "expected $expect, got exit status $status"
    elif [ "$expect" = same ] && ! cmp -s "$file" "$OUT/$name.out"; then
      diff "$file" "$OUT/$name.out" >&2 || true
      fail "$name" "expected the file to be its own rendering"
    else
      fixed_point "$name" "$OUT/$name.out"
    fi
    ;;
  *)
    printf '%s\n' "$expect" > "$OUT/$name.expect"
    if [ "$status" != 1 ]; then
      fail "$name" "expected exit status 1, got $status"
    elif ! cmp -s "$OUT/$name.expect" "$OUT/$name.err"; then
      diff "$OUT/$name.expect" "$OUT/$name.err" >&2 || true
      fail "$name" "the diagnostics differ from the -- expect: lines"
    else
      passed=$((passed + 1))
    fi
    ;;
  esac
done

# The documentation's examples: fenced blocks with no info string whose
# first line begins a definition or a comment. Each becomes a unit.
rm -f "$OUT"/doc_*.g
for doc in docs/lang.md docs/lang_research.md; do
  awk -v out="$OUT" -v stem="$(basename "$doc" .md)" '
    /^```/ {
      if (inblock) { inblock = 0; next }
      inblock = 1; keep = ($0 == "```"); first = 1; n++
      file = sprintf("%s/doc_%s_%02d.g", out, stem, n); next
    }
    inblock && keep {
      if (first && $0 !~ /^[ \t]*$/) {
        first = 0
        if ($0 !~ /^(fn|type|global|persist|raw) / && $0 !~ /^--/) keep = 0
      }
      if (keep) print > file
    }' "$doc"
done
for file in "$OUT"/doc_*.g; do
  [ -e "$file" ] || continue
  name="$(basename "$file" .g)"
  if ! "$LANG" fmt "$file" > "$file.out" 2> "$file.err"; then
    cat "$file.err" >&2
    fail "$name" "does not parse"
  else
    fixed_point "$name" "$file.out"
  fi
done

if [ "$failed" != 0 ]; then
  echo "lang/test.sh: $failed failed, $passed passed" >&2
  exit 1
fi
echo "lang/test.sh: $passed passed"
