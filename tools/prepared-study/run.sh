#!/bin/bash
# Supply the directory printed by a completed foundation-study/run.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
test -f "$1/results" && test -f "$1/.foundation-study" && test ! -e "$1/garden/.git" || exit 1
tmp=$(mktemp -d /private/tmp/selection.XXXXXXXX)
echo "Prepared study in $tmp"
touch "$tmp/.foundation-study"
cp -cR "$1/garden" "$tmp/garden"
cd "$tmp/garden"
python3 "$here/trace.py"
gmake -j12 build > ../build.log 2>&1
python3 -Bu "$here/guest.py" small | tee ../small.log
python3 -Bu "$here/guest.py" desktop | tee ../desktop.log
python3 -B "$here/compare.py" "$tmp" | tee ../comparison
python3 -B "$here/portable.py" "$tmp" | tee ../portable
