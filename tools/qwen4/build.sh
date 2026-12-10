#!/bin/sh
# build.sh: builds q4, the harness that runs src/sys/llm/qwen4.wgsl under the Dawn package that vzrun links
# (docs/m7.md 2). DAWN names the package's directory; by default the one the main checkout's make
# fetched.
set -e
cd "$(dirname "$0")"
if [ -z "$DAWN" ]; then
  top=$(git rev-parse --path-format=absolute --git-common-dir)/..
  DAWN=$(ls -d "$top"/_build/deps/dawn-* 2>/dev/null | head -1)
fi
[ -d "$DAWN/include" ] || { echo "build.sh: no Dawn package; run gmake in the main checkout or set DAWN" >&2; exit 1; }
# A failed compile leaves no q4, so the check at the end fails rather than pass on an old one.
rm -f q4
clang -O2 -std=c11 -Wall -Wextra -Werror -o q4 q4.c tok.c -I"$DAWN/include" "$DAWN/lib/libwebgpu_dawn.a" -lc++ \
  -framework Metal -framework QuartzCore -framework IOSurface -framework IOKit -framework Foundation -framework Cocoa 2>&1 |
  grep -v "built for newer\|warning: object file" || true
[ -x q4 ]
