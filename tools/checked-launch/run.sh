#!/bin/bash
# From the repository root. Keep all modified files inside an untracked archive.
set -euo pipefail
test -f apps/source.c
out=$(mktemp -d "$PWD/_checked.XXXXXX")
echo "Study in $out"
mkdir "$out/garden"
# The experiment patches the pre-production Source and init together.
git archive f1d6ae41d7f1f1ddc08c6e8fbf4b48fe821b8107 | tar -xf - -C "$out/garden"
cd "$out/garden"
cp tools/checked-launch/* ..
gmake -j8 build > ../build.log 2>&1
bash ../experiment.sh
