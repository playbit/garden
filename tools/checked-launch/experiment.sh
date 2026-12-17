#!/bin/bash
# Run only in the disposable archive made by run.sh.
set -euo pipefail
test -f ../guest.diff && test -f ../approve.py || exit 1
mkdir -p _build/prep
cp apps/{init.c,source.c,source_assets.h} lang/{run,share}.c ../{trace.mk,check.h} _build/prep/
patch -s -d _build/prep -p1 < ../guest.diff
cat > _build/prep/decision.h <<'EOF'
static const int exact_only = 0;
static const uint8_t approved[32], offered[32];
EOF

build_guest() {
    gmake -j8 -f Makefile -f _build/prep/trace.mk build > "../$1-build.log" 2>&1
    ./run.sh incognito=1 _build/tests/hello.bin > "../$1-hello.log" 2>&1
    grep -E 'hello from|sync:|batched:|cell 0: exit' "../$1-hello.log"
    grep -q 'cell 0: exit 0:' "../$1-hello.log"
}
build_guest local
bash ../ondemand.sh
python3 ../gateway.py
pids=()
for mode in before afterlate beforegap aftergap; do
    python3 ../home.py "$mode" &
    pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done
bash ../compare.sh
python3 ../verify.py
python3 ../report.py p0 p1 v0 v1 | tee ../table.md
python3 ../approve.py
build_guest recipient
python3 -u ../bench.py volatile after recipient | tee ../recipient.txt
