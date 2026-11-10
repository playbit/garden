#!/bin/bash
#
# Run clang-format on C source code and the app language's canonical
# renderer on .g files, writing both back.
#
# Arguments are forwarded to clang-format and honored for .g files where
# they apply. Some useful ones:
#   --dry-run   Just check formatting and exit 1 if files would be formatted.
#   --verbose   Print files being processed
#
set -euo pipefail
cd "$(dirname "$0")/.."

LLVM=${LLVM:-/opt/homebrew/opt/llvm}
[ -z "$LLVM" -a -x "$LLVM/bin/clang-format" ] || export PATH=$LLVM/bin:$PATH

# Only files git knows about (tracked, or untracked and not ignored): _build/
# holds the kernel tree and must never be formatted.
# 'git check-attr' is used to ignore files which have "linguist-generated" or "linguist-vendored"
# in .gitattributes
listfiles() {
  git ls-files --cached --others --exclude-standard -- "$@" |
    git check-attr --stdin linguist-generated linguist-vendored |
    grep -F ': unspecified' | cut -d: -f1 | sort -u
}

[ -n "${NO_CLANG_FMT:-}" ] || clang-format \
    --Werror \
    --style=file:tools/clang-format.yaml \
    -i \
    "$@" \
    $(listfiles '*.c' '*.h')

# .g files take their canonical rendering (docs/lang.md 2, "Syntax"), except
# the compiler's tests and the editor syntax's test, whose shapes are the
# point.
[ -z "${NO_GLANG_FMT:-}" ] || exit 0
dry=0
verbose=0
for arg in "$@"; do
  [ "$arg" = --dry-run ] && dry=1
  [ "$arg" = --verbose ] && verbose=1
done
status=0
for f in $(listfiles '*.g' ':!lang/test/*' ':!tools/sublime-text/*'); do
  if [ ! -x _build/lang ]; then
    echo "$0: warning: no _build/lang to format glang files (run ./build.sh) -- skipping glang files" >&2
    break
  fi
  [ $verbose = 1 ] && echo "Formatting $f"
  tmp="$(mktemp)"
  if ! _build/lang fmt "$f" > "$tmp"; then
    rm -f "$tmp"
    exit 1
  fi
  if cmp -s "$f" "$tmp"; then
    rm -f "$tmp"
  elif [ $dry = 1 ]; then
    echo "$f: not in canonical form" >&2
    rm -f "$tmp"
    status=1
  else
    mv "$tmp" "$f"
  fi
done
exit $status
