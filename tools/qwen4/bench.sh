#!/bin/bash
# bench.sh [N]: decode speed of q4 on this Mac: N tokens (default 128) after a short chat prompt,
# for each path in $VERS (default "2"), then with PROF=1 a GPU profile of one token, and for each
# label prefix in $SKIPS (comma lists, space-separated) the speed with those ops left out, which
# says what they cost. Waits up to 30 min for a CI job to end first. Run on pbmini2 from ~/glm-work/wg.
cd "$(dirname "$0")"
M=${M:-~/glm-work/gguf/qwen4-g-v8b-Q4_K_M-gi-t4/qwen4-g-v8b-Q4_K_M-gi-t4-00001-of-00001.gguf}
N=${1:-128}
t0=$(date +%s); while pgrep -x Runner.Worker >/dev/null && [ $(( $(date +%s) - t0 )) -lt 1800 ]; do sleep 20; done
P=$'<|im_start|>system\nReasoning effort is set to off.<|im_end|>\n<|im_start|>user\nWrite a function that sums a list.<|im_end|>\n<|im_start|>assistant\n<think></think>'
for v in ${VERS:-2}; do
  echo "== v$v; CI job: $(pgrep -x Runner.Worker >/dev/null && echo yes || echo no); load $(sysctl -n vm.loadavg)"
  Q4_V=$v ./q4 gen $M $N "$P" 2>&1 | grep -v "^weights\|^uploaded"
done
for s in $SKIPS; do
  echo "== without $s: $(Q4_SKIP=$s ./q4 gen $M $N "$P" 2>&1 | grep -o "generated in .*")"
done
[ -n "$PROF" ] && Q4_PROF=1 Q4_V=${VERS:-2} ./q4 gen $M 4 "$P" 2>&1 | sed -n '/GPU time/,$p' | head -40
