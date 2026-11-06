#!/bin/bash
#
# Run clang-format on source code.
#
# Arguments are forwarded to clang-format
# Some useful ones:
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

exec clang-format \
    --Werror \
    --style=file:tools/clang-format.yaml \
    -i \
    "$@" \
    $(git ls-files --cached --others --exclude-standard -- '*.c' '*.h' |
        git check-attr --stdin linguist-generated linguist-vendored |
        grep -F ': unspecified' | cut -d: -f1 | sort -u)
