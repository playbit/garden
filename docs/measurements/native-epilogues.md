# 2026-12-18, shared native restores, executable bytes and time

[M14, N6 and N7](../native_compiler_plan.md#smaller-native-functions) ·
[Original experiment](native-returns.md)

**Adopt sharing above 16 bytes.** The four prebuilt desktop programs
save 87,568 bytes. The upper end of the 95% interval for the change
in median time to Sketch's first canvas was +4.85%, within the 10%
execution budget.

## What changed

The first return of an app function keeps its restore and RET. For a
frame larger than 16 bytes, each later return branches back after its
own cleanup and result moves. A function has one frame size and save
mask. The branch preserves LR and uses the encoder's ordinary checked
displacement. The runtime page and compiler selection stay unchanged.

## Sketch

[The probe](../../tools/executable-pages/size/frames.py) edits private
copies of Gateway and Home. Gateway reads the counter just before asking
init to start the pushed client. It logs that time with the returned
cell ID. Home reads the counter immediately after publishing each displayed
tree until one contains a visible 512 × 512 image box. It logs that
tree's time and the owner. Require both IDs to match and independently
check that cell's visible canvas with the CLI.

The two EL0 processes share one VM's [virtual counter](../../cell/hcall.c)
at 24 MHz. The interval includes launch, Sketch, composition, display
cadence and tree publication. It excludes push, CLI startup and the wait
for console delivery. The 80 ms observer can no longer round this interval
up to its next poll. The endpoint is the inspector event. Physical
display latency remains unmeasured.

Use a fresh offline, offscreen guest with a 512 MiB disk for each arm.
Keep Source fixed. Switch Home, Gateway, GPU and Sketch together. Time
Home separately from the host boot request through observing its first
frame as in [N6](native-qualification.md). Discard one warm-up pair
per series, alternate which arm goes first and keep all measured pairs.
Report candidate median divided by control median minus one. For the 95%
percentile intervals resample whole pairs 10,000 times with replacement,
seed 460. The paired change in time is the median of the within-pair
differences.

The initial 80 pairs ran under changing load. Sketch took 56.90 ms
(28.71–816.83) → 57.01 ms (29.49–542.67), paired +0.14 ms.
The +0.19% estimate had a −16.74% to +25.03% interval. Home took
495.43 ms (438.17–730.61) → 492.21 ms (437.74–714.16).
The Sketch interval crossed the 10% budget, so we repeated the comparison
with 320 pairs.

| Workload | Control ms | Shared ms | Median change (95% interval) | Paired difference |
|---|---:|---:|---:|---:|
| Home | 481.51 (441.53–538.67) | 482.48 (443.66–527.80) | +0.20% (−0.38 to +0.70%) | −0.94 ms |
| Sketch | 41.07 (26.65–69.00) | 40.56 (26.25–69.24) | −1.24% (−6.22 to +4.85%) | +0.42 ms |

Sketch's median change was −2.54% in the 160 control-first pairs and
+0.69% in the 160 candidate-first pairs. The interval supports the
10% budget. It does not establish which executable is faster.

**One incomplete timing pair.** At pair 249 the CLI saw no first frame from
the candidate within two seconds. Home had hashed the image but logged
no canvas event before shutdown. No fault was recorded. We repeated both
arms of that pair and finished through pair 320. As a sensitivity check,
replace the retry with the original control and rank the timeout above
every completed candidate time. Sketch's median change becomes −1.06%
(−6.06% to +5.18%). This check cannot establish reliability.

### Follow-up launch checks

We also tested for stalls separately from timing, with other work active
on the Mac. With the probes installed, 1,000 control launches succeeded.
The candidate reached 549 consecutive canvases and missed the next.
Four seconds after the CLI deadline, Home and Sketch were both waiting
and the canvas was still absent. These series ran separately and ended
at the first failure or 1,000 starts.

We then alternated 1,000 fresh pairs with ordinary Home and Gateway.
Use the same launch sequence without the timestamp probes, check the
CLI first-frame result and wait up to five more seconds for the canvas
in the tree. Five controls and two candidates missed both checks.
In all seven cases a pointer move to (5, 5) revealed the canvas at the
next check 300 ms later. No cell fault was logged. This reproduces a
stall without the emitter change or the probes. The cause remains open.
These counts are too small to infer a difference in failure rates.

## Compilation and execution

Twenty pairs after warm-up, with each column showing median (minimum–maximum).
Compile from checked input to receipt of the flat bytes, including SDK and
reply transport, excluding boot, front end and cache. Use two persistent
VMs, fresh compiler cells, rotated program order and byte checks on every
reply. Run each prebuilt benchmark in a fresh incognito guest. The
four-exit loop checks ten million results by checksum. The QUIC vector
checks all 8 MiB transferred between its two endpoints per batch size.

| Workload | Control | Shared | Median change | Paired difference |
|---|---:|---:|---:|---:|
| Compile Hello, ms | 3.63 (3.27–4.96) | 3.61 (3.38–5.66) | −0.68% | +0.12 |
| Compile QUIC, ms | 96.34 (95.31–126.74) | 95.92 (95.04–127.99) | −0.43% | −0.29 |
| Compile Sketch, ms | 89.62 (88.42–116.63) | 89.96 (87.84–122.19) | +0.38% | −0.31 |
| Compile Home, ms | 453.29 (447.17–597.21) | 449.30 (444.96–606.78) | −0.88% | −1.51 |
| Hello sync, ns/op | 1,124 (1,113–1,204) | 1,127 (1,111–1,191) | +0.27% | +3 |
| Hello batch, ns/op | 5 (5–7) | 5 (5–7) | 0% | 0 |
| Four exits, ns/call | 1.442 (1.275–1.616) | 1.385 (1.340–1.595) | −3.95% | −0.024 |
| QUIC batch 1, ms | 312.09 (302.78–355.79) | 319.36 (303.08–358.53) | +2.33% | +3.81 |
| QUIC batch 8, ms | 289.24 (275.24–326.81) | 292.80 (280.20–327.76) | +1.23% | +1.95 |

Hello and the minimum-frame loop are byte-identical controls. Their
differences illustrate noise, especially the whole-nanosecond quantization
of the batched time. QUIC's 95% intervals were −0.49% to +3.95% and
−0.46% to +4.18%. There is no evidence here for a speedup.

## Flat executables

Use the ordinary apps without the probes. Count the complete flat file
including alignment, asset list and program trailer. Blocks are declared
2 MiB units and stay the same in each pair.

| Program | Control B | Shared B | Saved B | Branches | Blocks |
|---|---:|---:|---:|---:|---:|
| Hello | 25,184 | 25,184 | 0 | 0 | 1 |
| Printers | 26,312 | 26,264 | 48 | 3 | 1 |
| GPU | 146,560 | 144,960 | 1,600 | 33 | 3 |
| Gateway | 220,480 | 214,176 | 6,304 | 140 | 23 |
| Vault | 336,192 | 325,792 | 10,400 | 214 | 3 |
| QUIC | 487,216 | 460,784 | 26,432 | 558 | 9 |
| Sketch | 554,592 | 540,032 | 14,560 | 317 | 8 |
| Compositor | 888,848 | 853,872 | 34,976 | 780 | 47 |
| Home | 1,973,904 | 1,908,800 | 65,104 | 1,516 | 54 |

Home, Gateway, GPU and Sketch total 2,895,536 → 2,807,968 bytes,
saving 87,568 bytes. The compiler test cell grows 464,524 → 464,684
bytes. These file sizes do not measure resident memory or network
traffic. The historical N7 Home used the retired `std.instance.publish`
and no longer exports. Both arms use current source.

## Reproduce

Use a fresh worktree with the history of `89ae5903` (baseline `src` tree
`fcdd050172457624f5a92e43a5896db5bea93dfa`). The control replaces only
the emitter in a copy of the tree with that revision's file. The
candidate is the ordinary compiler test cell. Run the scripts serially
from the root with assertions enabled. Use the [native suite
recipe](../running.md#native-g-compiler) for correctness checks.

```sh
gmake -j10
d=tools/executable-pages/size
python3 -Bu "$d/run.py" > _build/size.log
python3 -Bu "$d/frames.py" > _build/canvas.log
python3 -B "$d/census.py" _build/size.log _build/canvas.log
```

The first timing series used the [disposable prototype](native-returns.md)
and 80 pairs. For the repeat, both compiler test cells and all 22
ordinary and instrumented program files matched the original
binaries byte for byte. The driver stops on a missed first frame.
For the interrupted run, keep pairs 1–248 and call `trial` again for
249–320 in the same alternating order. Keep the incomplete observation
separately for the sensitivity check.

Apple M5 Max Mac17,7, 18 logical CPUs, 128 GiB, macOS 27.2 (26B123),
16 KiB host pages, Homebrew LLVM 23.1.5, ordinary cell flags. Same
[Garden VM and kernel](native-returns.md#reproduce) as the original
experiment, four vCPUs, 2 GiB, Linux 7.3.3 with 4 KiB pages, EL0 without
nesting, target 0x001097fb. No Pi or browser timing.
