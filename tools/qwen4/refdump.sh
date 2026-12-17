#!/bin/bash
# refdump.sh NAME PROMPT N: llama.cpp's reference for q4 check, in ~/glm-work/wg/ref-NAME.
# PROMPT is the text, or @FILE for a file's text. DUMP_FROM=K saves only positions K on.
cd ~/glm-work/wg; ulimit -n 8192
M=~/glm-work/gguf/qwen4-g-v8b-Q4_K_M-gi-t4/qwen4-g-v8b-Q4_K_M-gi-t4-00001-of-00001.gguf
rm -rf ref-$1
case "$2" in @*) P=(-f "${2#@}");; *) P=(-p "$2");; esac
DUMP_DIR=ref-$1 DUMP_LAYERS=${DUMP_LAYERS:-0,1,2,3,7,39} ./dump -m $M "${P[@]}" -n $3 -ub 1 -b 1 -c 4096 -ngl 999 \
  -ot per_layer_token_embd=CPU --load-mode mmap --lazy-mode on 2> ref-$1.log
tail -3 ref-$1.log; wc -l ref-$1/tokens.txt; ls ref-$1/t | wc -l
