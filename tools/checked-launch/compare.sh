#!/bin/bash
set -eu
python3 -u ../bench.py volatile before v0 > ../v0.txt 2>&1 & vb=$!
python3 -u ../bench.py volatile after v1 > ../v1.txt 2>&1 & va=$!
sleep 13
python3 -u ../bench.py persistent before p0 > ../p0.txt 2>&1 & pb=$!
python3 -u ../bench.py persistent after p1 > ../p1.txt 2>&1 & pa=$!
failed=0
for pid in "$vb" "$va" "$pb" "$pa"; do
    wait "$pid" || failed=1
done
for run in v0 v1 p0 p1; do
    grep -H '^passed' "../$run.txt" || tail "../$run.txt"
done
exit "$failed"
