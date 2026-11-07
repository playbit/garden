#!/bin/sh
# lang/test.sh: the compiler's tests (docs/lang_plan.md 1, "Tests are
# programs"). Run by build.sh after _build/lang is built; a failing test
# fails the build.
#
#   lang/test/<name>.g   a program and, in comments at its top, what the
#                        compiler must do with it, one of:
#     -- expect: ok      `lang check` is silent and the rendering is a fixed point
#     -- expect: same    `lang check` is silent and the file is its own rendering
#     -- expect: <line>  `lang check` prints exactly these lines, in order
#     -- fmt: ok         the rendering is a fixed point; check is not run
#     -- fmt: same       the file is its own rendering; check is not run
#                        and, beside "-- expect:", optionally
#     -- only: <name>    check runs as `lang check file.g <name>`: that
#                        definition and what it depends on
#   docs/lang.md, docs/lang_research.md
#                        every fenced code example (a block with no info
#                        string whose first line begins a definition or a
#                        comment) checks clean and renders as a fixed point
#
# Why two markers: "-- expect:" is what `lang check` does with a program,
# the parser's errors included, since check parses first. The renderer's
# own tests are shapes of syntax whose names resolve to nothing, and
# "-- fmt:" keeps them out of check.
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

# render <test> <file> <ok|same>: the file renders, as a fixed point or to itself
render() {
  if ! "$LANG" fmt "$2" > "$OUT/$1.out" 2> "$OUT/$1.err"; then
    cat "$OUT/$1.err" >&2
    fail "$1" "does not render"
  elif [ "$3" = same ] && ! cmp -s "$2" "$OUT/$1.out"; then
    diff "$2" "$OUT/$1.out" >&2 || true
    fail "$1" "expected the file to be its own rendering"
  else
    fixed_point "$1" "$OUT/$1.out"
  fi
}

# clean <test> <file> [<name>]: check is silent
clean() {
  if ! "$LANG" check "$2" ${3:-} > /dev/null 2> "$OUT/$1.check" || [ -s "$OUT/$1.check" ]; then
    cat "$OUT/$1.check" >&2
    fail "$1" "expected check to be silent"
    return 1
  fi
  passed=$((passed + 1))
}

for file in lang/test/*.g; do
  name="$(basename "$file" .g)"
  expect="$(sed -n 's/^-- expect: //p' "$file")"
  fmt="$(sed -n 's/^-- fmt: //p' "$file")"
  only="$(sed -n 's/^-- only: //p' "$file")"
  if [ -n "$fmt" ] && [ -z "$expect" ]; then
    render "$name" "$file" "$fmt"
    continue
  fi
  if [ -z "$expect" ] || [ -n "$fmt" ]; then
    fail "$name" "needs one of -- expect: and -- fmt:"
    continue
  fi
  case "$expect" in
  ok | same)
    clean "$name" "$file" "$only" && render "$name" "$file" "$expect"
    ;;
  *)
    printf '%s\n' "$expect" > "$OUT/$name.expect"
    status=0
    "$LANG" check "$file" $only > /dev/null 2> "$OUT/$name.err" || status=$?
    if [ "$status" != 1 ]; then
      cat "$OUT/$name.err" >&2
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
  clean "$name" "$file" && render "$name" "$file" ok
done

if [ "$failed" != 0 ]; then
  echo "lang/test.sh: $failed failed, $passed passed" >&2
  exit 1
fi
echo "lang/test.sh: $passed passed"
