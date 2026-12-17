#!/bin/bash
# Run from the Garden repository. This never patches a checkout.
set -euo pipefail
study=$(cd "$(dirname "$0")" && pwd)
test -x _build/vzrun && test -f _build/bedrock || { echo "Run gmake in the checkout first" >&2; exit 1; }
tmp=$(mktemp -d /private/tmp/garden-foundation.XXXXXXXX)
echo "Disposable export and logs in $tmp"
touch "$tmp/.foundation-study"
mkdir "$tmp/garden"
git archive 1649da74cce79791049f1da952853d7604a05443 | tar -xf - -C "$tmp/garden"
cd "$tmp/garden"
python3 "$study/meter.py"
gmake -j12 build > ../baseline.build 2>&1
python3 -u "$study/exercise.py" baseline | tee ../baseline.log
python3 "$study/split.py" | tee ../delta
gmake -j12 build > ../prototype.build 2>&1
./run.sh _build/tests/hello.bin 2>&1 | tee ../hello.log
grep -q 'cell 0: exit 0:' ../hello.log
python3 -u "$study/exercise.py" prototype | tee ../prototype.log
python3 -u tests/installed-garden.py | tee ../desktop.log
cd "$study/../.."
python3 -u "$study/legacy.py" "$tmp" | tee "$tmp/legacy.log"
python3 "$study/report.py" "$tmp" | tee "$tmp/results"
