# 2026-12-22, native Dawn on the Raspberry Pi 5

Raspberry Pi 5 Model B Rev 1.0, 8 GB, Active Cooler. Native arm64,
no nesting. Touch Display 2 in landscape at 1280 × 720. Garden Linux
7.3.10-garden-pi5, 4 KiB pages, RAM store. Use one-shot paired
`pi5-kms` boots with the same compiler, seed source, compact coverage,
OpenGL ES, panel conversion and two-buffer KMS presenter.

## Host controls

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. One headless
Garden VM using Virtualization.framework, Linux 7.3.3, 4 KiB guest pages,
EL0 cells, no nested virtualization. Run `./run.sh _build/tests/hello.bin`
before changing the ring transport and after sharing it with the Pi.

| Build | Synchronous NOP (ns) | Batched NOP (ns) |
|---|---:|---:|
| Before | 1144 | 6 |
| Native Pi host changes | 1229 | 7 |
| Temporary scheduling build, Pi policy inactive on Mac | 1088 | 5 |
| Final build with scheduling experiment removed | 1097 | 5 |

One million calls per column, one run each. The after run overlapped
the Dawn cross-build. These are smoke checks, insufficient to attribute
a change in synchronous or batched NOP cost.

## Pi OS replay

On Raspberry Pi OS Linux 6.18.39+rpt-rpi-2712, replay a captured Home
stream through the native ring using a 6 MiB memfd and a socket pair.
Dawn selected V3D 7.1.7.0, OpenGL ES 3.1, Mesa 26.2.0. With an additional
stream opened and sent a malformed command, the second stream received
`GPU_GONE_WIRE`. The first still reached the end of the capture.
This replay exercises the readback path. Measure presentation on Garden.

## Code generation

The Pi reported Cortex-A76 (MIDR 0x414fd0b1). Compare its Linux
feature list with `clang --target=aarch64-linux-gnu -mcpu=cortex-a76
--print-enabled-extensions`. Clang 23.1.5 includes Advanced SIMD,
FP16, dot product, RDM, RCpc, LSE, DPB, CRC, AES, PMULL and SHA.
The Pi has no SVE. Inspect `ninja -C _build/kms/out -t compdb` for
the effective CPU and optimization level. All 1,148 arm64 object
rules use `-mcpu=cortex-a76 -O3`, including Dawn, Tint and the wire.
The build keeps normal floating-point semantics.

Replay the compilation of BindGroup.cpp and BindingInfo.cpp with
`-Rpass=slp-vectorizer` and a disposable output. Clang reported
vectorized stores in both. Disassembly of the built archive shows
two-lane 64-bit and four-lane 32-bit vector adds. The stripped
service also contains `casal` and `ldaddal`.

## Interactive tests

Repeat the [cached rail test](pi5-pace.md) over paired Ethernet.
Alternate 40 and 200 px excursions for four five-second drags, then
repeat each excursion for twelve seconds. Count completed presentation
acknowledgments over wall time. Capture pixels only outside timed motion.
Measure the upper tail on the final 256 intervals of each longer run.
The first frame time starts at Linux startup and excludes firmware and
kernel loading. Archives are compressed initramfs sizes in bytes.

The [previous interactive image](pi5-pace.md#interactive-image)
presented 606 and 610 times in twelve seconds. With native Dawn and
generic arm64 code generation the four short runs each presented
300 times and both longer runs presented 720 times. The p99 intervals
were 16.67 and 16.66 ms. Home first presented at 4,002 ms. Screenshots
at 24 px displacement before and after the first drag and back at
rest matched the previous image pixel for pixel. No readbacks during
timed motion. This build already reached the panel limit.

The final Cortex-A76 build reached the first KMS acknowledgment
3,845 ms after Linux startup, compared with 4,270 ms on the earlier
interactive image. The two temporary scheduling builds took 3,691
and 3,915 ms, both before starting the workers. These single boots
do not isolate an effect of CPU targeting. The final paired archive
was 92,468,725 bytes. Ordinary KMS was 89,291,203 bytes and the gzip
framebuffer variant was 105,211,077 bytes. All three archives included
the 6,802,760-byte native service. Only the paired image carried the
debug service and its key.

Each short run presented 300 times. The three pixel comparisons again
had zero differing pixels. The only three display copies were explicit
screenshots. The timed samples stop before button release.

| Excursion | Flips | Seconds | Median (ms) | p90 (ms) | p99 (ms) | Max (ms) |
|---|---:|---:|---:|---:|---:|---:|
| 40 px | 721 | 12.0011 | 16.6562 | 16.6601 | 16.6645 | 16.6681 |
| 200 px | 720 | 12.0008 | 16.6563 | 16.6598 | 16.6758 | 16.6812 |

Both runs are consistent with a 60 Hz panel. The Mac brackets the
motion with two Ethernet stats requests. The boundaries can count
an extra flip. These measurements describe presentation cadence,
not end-to-end touch latency.

## CPU contention

In a temporary paired image, apply the policy to the Linux tasks of
Home (cell 0, includes the compositor) and the GPU relay (cell 1).
Leave their Bedrock threads, the native Dawn process and the KMS
presenter on existing policies. Check each policy and affinity change
with `sched_getscheduler` and `sched_getaffinity`. Pin both tasks to
logical CPU 3 for the affinity test. Use `SCHED_RR` at priority 1
for the real-time test. The existing display holder's Bedrock thread
uses `SCHED_FIFO` at priority 2.

Eight ordinary CPU-bound threads in the unprivileged debug process
run from 60 to 172 seconds of Linux uptime. Each performs batches of
65,536 integer multiply-adds on private data. Check the active worker
count at both ends of each drag. This models runnable CPU competition.
It omits memory traffic, doorbells and Bedrock contention from busy cells.

Run the four policies in table order and then reverse order. Allow
14 seconds per policy. Within each window drag the title 200 px back
and forth for nine seconds with one pointer request every 8 ms. Count
completed flips over wall time, including any cursor-only frames. In
the second boot restrict just the competing threads to CPUs 0–2,
checking each mask. CPU 3 remains available to the kernel and all
other processes. This leaves three cores for the competing work.

| Home and GPU relay | Workers on CPUs 0–3, flips/s | Workers on CPUs 0–2, flips/s |
|---|---:|---:|
| Ordinary, unpinned | 31.44, 38.77 | 43.99, 43.66 |
| Ordinary, pinned | 0, 0 | 59.99, 59.99 |
| RR, pinned | 41.33, 35.99 | 59.99, 60.00 |
| RR, unpinned | 31.44, 29.99 | 31.66, 33.22 |

All four unloaded controls completed 540 flips each. During both
zero-flip windows the Mac completed all 1,125 requests. The counter
resumed in the following window. This measures a presentation stall.
It does not identify where execution stopped. The first pinned RR
window also had a separate stats and log check during motion.

With workers excluded from CPU 3, the title moved 24 px at the start
of every test. All four pinned runs completed 540 flips each. Their
final 256 intervals had maxima below 16.75 ms. No timed run copied
the display back. The strongest result came from keeping background
work away from the pinned pair. RR added no observed benefit there.
Keep the production policy unchanged. A cell-tree test should measure
IPC latency and background progress alongside frame intervals before
committing a core to this role.

## Two visible windows

After the workers stopped and normal scheduling resumed on the second
trial, open Source → main → tide_clock → main and run it. During
browsing Home reported truncated source output. A tree request during
launch timed out. Subsequent queries succeeded. The new cell's clock
and bar chart appeared beside Home. Screenshots 55 seconds apart
showed the minute advancing.

With both windows visible, start the clock title at (968, 16). Check
that the title moves 24 px, return it to the origin, then run the
twelve-second drags. A prior attempt selected a hidden label and is
excluded. Both timed drags completed 1,500 moves with zero readbacks.

| Excursion | Flips | Seconds | Flips/s | Median (ms) |
|---|---:|---:|---:|---:|
| 40 px | 181 | 12.001 | 15.08 | 66.62 |
| 200 px | 189 | 12.000 | 15.75 | 66.62 |

Neither run fills the entire interval history. The upper end includes
earlier activity. The [whole-window translation](../../src/sys/desktop/gpu.g)
requires exactly one Home frame. The smaller layer cache also excludes
partially clipped windows and embedded cells within the layer. The
single-window result does not extend to this scene.

## Ring review control

Repeat the headless Mac hello control around the Pi event polling
change on the same M5 Max with main through #754. One million operations
each. Before, 1,228 ns synchronous and 6 ns batched. After, 1,109 ns
and 5 ns. The new poll runs only on Linux hosts. These numbers check
the shared transport build and do not measure Pi scheduling.
