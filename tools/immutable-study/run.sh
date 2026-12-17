#!/bin/bash
# Run from Garden. Build and modify only a disposable export.
set -euo pipefail
study=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d /private/tmp/garden-immutable.XXXXXXXX)
echo "Export, disks and logs in $work"
mkdir "$work/garden"
git archive 0c631bb4aa6fd8dcb975b124063ca7ce4ccecc3d | tar -xf - -C "$work/garden"
cd "$work/garden"
gmake -j12 build > ../build.log 2>&1
python3 "$study/prepare.py"
gmake -j12 _build/bedrock _build/app.env > ../instrumented.log 2>&1
tools/build-app.sh apps/init.c
python3 -u "$study/exercise.py" | tee ../results
