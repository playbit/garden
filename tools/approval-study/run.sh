#!/bin/bash
# From the repository root. Patch and build a clone of the base commit in a
# new temporary directory, then boot every case there. Without _build/deps in
# this checkout, the build downloads the pinned packages gmake needs.
set -euo pipefail
root=$PWD
here=$root/tools/approval-study
base=030991f2654aec7c92e9ee5d4876f14fdd2b0164
test -f "$here/guest.diff"
# A short path, for Unix sockets. The disks stay outside the guest's share:
# a profile inside it gets no persistent key.
out=$(mktemp -d /tmp/approval.XXXXXX)
echo "Study in $out"
git clone -q --shared --no-checkout "$root" "$out/g"
cd "$out/g"
git checkout -q --detach "$base"
if [ -d "$root/_build/deps" ]; then
  mkdir _build
  cp -cR "$root/_build/deps" _build/deps
fi
git apply "$here/guest.diff"
mkdir tools/approval-study
cp "$here"/{exercise.py,tamper.c} tools/approval-study/
gmake -j8 > "$out/build.log" 2>&1
python3 tools/approval-study/exercise.py prepare "$out/disks"
python3 tools/approval-study/exercise.py cases "$out/disks" "$@"
echo "Results in $out/disks/results.jsonl"
