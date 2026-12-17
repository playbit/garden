#!/bin/bash
# Run from the Garden repository on Apple silicon. Never patch the caller's tree.
set -euo pipefail
study=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d /private/tmp/garden-life.XXXXXXXX)
echo "Disposable export and results in $tmp"
mkdir "$tmp/garden"
git archive ce071c76d3a52dbc58bd08d3b4116a22a42dc692 | tar -xf - -C "$tmp/garden"
cd "$tmp/garden"

check_build() {
    gmake -j8 > "$tmp/$1.build" 2>&1
    ./run.sh incognito=1 _build/tests/hello.bin 2>&1 | tee "$tmp/$1.hello"
    grep -q 'cell 0: exit 0:' "$tmp/$1.hello"
}

trial() {
    python3 -uB "$study/study.py" prepare "$tmp/$1" "$2" | tee "$tmp/$1.builds"
    python3 -uB "$study/study.py" "$3" "$tmp/$1" | tee "$tmp/$1.results"
}

check_build catalog
trial old30 30 catalog
trial old40 40 catalog
git apply --check "$study/live.patch"
git apply "$study/live.patch"
check_build live
trial live30 30 sequential
trial live40 40 sequential
trial long 1000 sequential
trial overlap 17 concurrent
python3 -B "$study/projection.py" "$tmp/overlap" | tee "$tmp/indexes"
