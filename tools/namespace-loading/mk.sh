#!/bin/sh
# build a batch.bin from this tree with the frozen control compiler and an image: mk.sh NAME
set -e
N=$1; O=_build/exp/$N; mkdir -p $O
_build/lang check _build/native/seed/src batch.main > $O/check.log 2>&1 || { head -20 $O/check.log; exit 1; }
python3 tools/native-build.py --jobs 1 --image _build/exp/base/image.cpio --tree _build/native/seed/src --out $O/stage batch.main
cp $O/stage/batch.main.bin $O/batch.bin
sed "s# [^ ]*/batch.bin # $O/batch.bin #" _build/exp/base/image.list > $O/image.list
_build/linux/gen_init_cpio -t 0 $O/image.list > $O/image.cpio
shasum -a 256 $O/batch.bin
