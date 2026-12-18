# 2026-12-18, native G programs, bytes per executable

[M14, N6 and N7](../native_compiler_plan.md#n6-run-g-hello-and-the-language-suite) ·
[Independent size study](../shared-code.md#plan-after-n7) ·
[Qualification measurements](native-qualification.md)

**Candidate for further testing — share restores in frames above 16 bytes.**
The flat link saved 26,432 bytes in QUIC (5.4%), 14,544 in Sketch
(2.6%) and 63,664 in current Home (3.3%).
Each program gets the saving on its own. It requires no other installed
code, placement policy or new runtime contract. This is a measurement
with a disposable compiler. The checked-in backend is unchanged.

## Why the ratios differ

All figures are bytes. The first three pairs reproduce the qualification
workloads. Use Home source from `be30376c` for that row and current
source for the other two. With the qualification revision of
`tests/compiler/coro.c` alone substituted in the reference link, the
three native totals are **487,088, 554,368 and 1,887,376**, exactly
the old lengths. The current coroutine object adds 128 file bytes
to each. Keep it in both arms below, including for the old Home source.
The last two pairs show the current Home and the small-program floor.

| Program | Backend | App unit text | Native C helpers | Cell and library text | Native pool | Other RO | RW | Asset list | Pad | Total¹ |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| QUIC | C | 224,756 | 0 | 42,892 | 0 | 25,841 | 8 | 0 | 23 | 293,724 |
| | G | 367,288 | 40,320 | 49,660 | 14,226 | 15,494 | 4 | 0 | 20 | 487,216 |
| Sketch | C | 229,136 | 0 | 64,916 | 0 | 143,115 | 8 | 112 | 33 | 437,524 |
| | G | 289,736 | 49,112 | 67,136 | 131,677 | 16,489 | 4 | 112 | 26 | 554,496 |
| N7 Home | C | 1,677,844 | 0 | 65,648 | 0 | 252,170 | 8 | 400 | 386 | 1,996,660 |
| | G | 1,509,012 | 52,644 | 67,456 | 241,271 | 16,489 | 4 | 400 | 24 | 1,887,504 |
| Home | C | 1,735,596 | 0 | 65,648 | 0 | 256,188 | 8 | 400 | 376 | 2,058,420 |
| | G | 1,540,248 | 52,644 | 67,456 | 244,625 | 16,489 | 4 | 400 | 26 | 1,922,096 |
| Hello | C | 12,608 | 0 | 41,552 | 0 | 7,450 | 0 | 0 | 8 | 61,822 |
| | G | 1,508 | 6,720 | 11,284 | 145 | 5,313 | 4 | 0 | 6 | 25,184 |

¹ Add 64 header bytes and 140 program trailer bytes in every row.

## Counting

Use the sizes of **live input sections** in the link maps. Give the
first 64 bytes to the header (including both branch instructions).
Give the rest of startup to cell text. Split the native object's
`.text` at the end of the contiguous function symbols, checked against
the ELF `$d` mapping. The pool includes literals, names, applicable
stack and schema tables and namespace metadata. Count other read-only
sections separately. The residual is linker alignment, including gaps
inside output sections. Alignment already inside an input remains there.
BSS is absent, as are external assets. The asset list holds IDs.

The C unit includes the generated runtime, inlined helpers, coroutine
bodies and LLVM outlines. Native has separate objects from
`tests/compiler` and both link parts of `cell` and `cell-lib`.
Compare total text first. Moving a helper between columns earns nothing.

- **QUIC** has 189,620 extra text bytes. The generated unit alone
  grows by 142,532. It emits 360 separate bodies. The app path goes
  straight from [lowering to allocation and encoding](../../src/sys/compiler/program.g),
  without the runtime page's optimization passes or Clang's inlining.
  Checks and restores below account for substantial space even before
  the 29,304 bytes of live native coroutine support.
- **Sketch** adds 111,932 text bytes, split between 60,600 in the unit
  and 51,332 in external support. Its large immutable payload appears
  on both sides. Combining the pool and RO gives just 5,051 extra bytes.
- **N7 Home** saves 114,380 text bytes. The [C emitter](../../lang/cco.c)
  expands suspending calls into a state machine inside each root.
  The surviving `co_own`, `co_desktop` and `co_converse` symbols occupy
  453,948, 153,540 and 39,568 bytes. Compare 36,368 total named
  `co_` bytes in QUIC and 39,036 in Sketch. In Home's emitted C,
  `co_own` alone has 358 case labels and 4,061 literal `G_FAIL`
  occurrences, including 294 copies of the same division failure in
  `tell`. These are source counts before LLVM. Native uses
  [saved contexts](../../tests/compiler/context.S) and ordinary calls.
  Its `sys.desktop.own` is 12,796 bytes plus separately counted callees.
  Subtracting those two symbols directly would overstate the saving.
- **Hello** links 23,548 fewer external text bytes even including native
  helpers. Its C map retains 13,932 bytes of `cell-lib/kv.o`, 6,780
  of `kvt.o` and 4,980 of `cell/kv.o`. Native avoids that fixed cost.
  A single percentage cannot describe these programs.

## Where the native instructions go

These are subsets of app text. Entry and exit cover frame setup and
teardown including RET. Spills count 64-bit SP-relative transfers to
read slots below the frame size, excluding saves. Stack arguments
are above the frame or write-only on the outgoing side. This lower
bound misses any write-only spill. Dead bytes can overlap other columns.

| Program | Functions | Entry B | Exit B | Spill B | Failure paths B | Index and slice edges → targets | Dead B |
|---|---:|---:|---:|---:|---:|---:|---:|
| QUIC | 360 | 14,432 | 43,092 | 6,600 | 54,460 | 1,945 → 795 | 0 |
| Sketch | 293 | 10,620 | 26,980 | 7,556 | 38,368 | 1,289 → 442 | 0 |
| N7 Home | 1,641 | 60,448 | 129,536 | 30,700 | 174,036 | 5,958 → 2,269 | 112 |
| Home | 1,670 | 61,600 | 132,564 | 31,300 | 176,220 | 5,998 → 2,291 | 112 |

**Checks.** A normal failure takes seven instructions. ADRP and ADD
address the name, three moves supply length, statement and reason,
BL calls `app_failure` and BRK faults in the caller. An uninitialized
global adds two address instructions. The counts exclude the predicates
and incoming branches. QUIC has 630 index, 165 slice and 618 overflow
targets. Indexing uses an unsigned compare. A slice checks nonnegative
low, ordered endpoints and high within length. The encoder already
coalesces empty failures by site, reason and origin. Sharing a single
trap across sites would lose the distinct fault PC. Consider sharing
argument setup only if keeping individual traps and evaluation order
pays for the extra branches. Do not count the entire column as removable.

**Reachability and duplicates.** Follow CALL26 and taken-address
relocations from `cell_main`. All ten objects reach every generated body
under this conservative rule. Walk local direct branches from each
entry, stop at RET, BRK and `app_exit`, and allow both conditional legs.
This finds 44 dead bytes in Hello after exit. It cannot prove a predicate
constant or a callback unused. Whole-function section GC has little
to work with here.

Matching instruction templates **and all relocation tuples** leaves
120 excess bytes in QUIC, zero in Sketch and 776 in Home. Normalize
only a recognized diagnostic name address to the bytes it spells.
This raises the candidate counts to 592, zero and 18,996. These are
screens for reuse. Taking a function's address can make merging observable.

- QUIC and Sketch have no repeated qualified definition names. Home
  has 207 bodies under 55 repeated names, 219,300 bytes in all.
  [Export](../../tests/compiler/export.c) distinguishes the concrete
  instance, stack plan and relative base. Six `std.scene.host.retile`
  bodies share a code hash with different relative bases. Hash equality
  alone cannot justify one implementation.
- Generic `std.wgpu.put` accounts for 45 bodies, 42 hashes and 24,432
  bytes in both Home and Compositor. Of those, 16,864 bytes repeat
  after name normalization. Investigate factoring the common padding
  loop out of [put](../../src/std/wgpu.g) before adding a general
  function merger. It cannot help QUIC or Sketch.
- **SDK overlap.** Home contains 1,592 bytes of G functions named
  `print*` and 396 bytes of C `app_print*` text. No direct generated
  calls to those C printers remain. Diagnostics and scheduler code
  still need them. Explicit printer calls share the G buffer with print
  expressions. An SDK failure must not flush partly formatted G output.
  QUIC also emits 1,586 calls to memmove and 641 to memset, 8,908
  bytes of BL alone. These calls share implementations. Removing copies
  requires proving lifetime and aliasing, and counting their arguments
  separately.

## One restore per function

Each app function has one static frame layout and save mask.
[Return lowering](../../src/sys/compiler/arm64.g) puts the result in
x0 and, for a pair, x1. It then repeats the same loads into x19–x28
as needed, restores FP and LR, adds the frame size to SP and returns.
The first exit can own that suffix. Record its byte offset immediately
**after** its result moves. Each later exit keeps its own moves and
uses one backwards `B` to that offset. It doesn't write LR. Every entry
has a prologue, so zero is available as the unset offset. The existing
encoder checks the displacement. No additional fixup list is needed.

This removes repeated register loads, SP adjustments and RETs from the output.
It adds one integer to the function-local Layout and a branch in the
emitter. It deletes no compiler pass. The first restore stays inline,
so a one-return function pays nothing. It leaves the runtime page,
frame size, data stack, cleanup before return and failure path alone.
An extra taken branch at later exits is the cost.

In Sketch, `std.text.line_break.boundary` (`g211`) has a 128-byte
frame. At each of 42 returns it loads x19 through x27, FP and LR,
adds 128 to SP and returns. Keep the first 13 words and replace
41 copies with one word each. That's **1,968 bytes**, from 6,280
to 4,312. Use `llvm-objdump --disassemble-symbols=g211` on both
Sketch objects. QUIC's `std.quic.transport.frames` saves 1,176 bytes.

I would **leave minimum frames alone**. The four-exit loop below
suggested a branch cost. Setting the shared offset only when
`l.frame > 16` keeps the loop byte-identical and gives up just
72 instruction bytes in QUIC, 432 in Sketch and 1,260 in Home.
This is a single condition on the existing layout. It does not
require detecting leaf functions or omitting frame records.

| Program | Baseline B | All frames B | Larger frames only, file B | Saved B | Returns redirected | Complete RX pages before → after |
|---|---:|---:|---:|---:|---:|---:|
| Hello | 25,184 | 25,184 | 25,184 | 0 | 0 | 6 → 6 |
| GPU | 146,560 | 144,960 | 144,960 | 1,600 | 33 | 35 → 35 |
| Gateway | 220,480 | 214,176 | 214,176 | 6,304 | 140 | 53 → 52 |
| Vault | 336,192 | 325,776 | 325,792 | 10,400 | 214 | 82 → 79 |
| QUIC | 487,216 | 460,704 | 460,784 | 26,432 | 558 | 118 → 112 |
| Sketch | 554,496 | 539,520 | 539,952 | 14,544 | 317 | 135 → 131 |
| Compositor | 888,848 | 853,296 | 853,872 | 34,976 | 780 | 216 → 208 |
| N7 Home | 1,887,504 | 1,824,256 | 1,825,472 | 62,032 | 1,437 | 460 → 445 |
| Home | 1,922,096 | 1,857,168 | 1,858,432 | 63,664 | 1,481 | 469 → 453 |

The last three columns use the restricted variant. Only generated
instructions and resulting alignment change in length. For example,
QUIC loses 26,436 instruction bytes and gains four padding bytes.
The compiler cell itself grows from 462,508 to 462,652 bytes for all
frames or 462,668 with the exception. No app's declared 2 MiB block
count changes. QUIC stays at nine. Sketch stays at eight.

For a dedicated QUIC installation the provider alone needs 119 → 113
4 KiB pages rounded up. A transfer of the raw file saves 26,432 bytes,
or just 714 bytes if individually compressed with zlib level 9.
Count Home, Sketch, Gateway and GPU once each and hold Source fixed.
Their total falls from 2,843,632 to 2,757,520 bytes, or 696 → 675
pages rounding each up. Compressed separately that is 1,150,978 →
1,149,146 bytes. These are file and compression calculations. Neither
measures network traffic, store overhead or resident frames.

Rerunning the [independent Text model](independent-code-groups.md)
on Sketch and Home leaves the same 48 functions and six private slots.
They go from 51,840 to 46,340 code bytes. With 250 name bytes,
the identical group takes 12 pages instead of 13. Under that study's
one private stub page and 128 metadata bytes per image, the potential
**additional** saving falls from 36,608 to 32,512 bytes. No grouped
image was executed. This experiment changed neither function placement
policy nor literal order.

## Timing protocol

One warm-up pair, then ten alternating pairs per workload per variant.
Each cell gives median (minimum–maximum). Compare within a pair of
columns. Other builds and VMs were active, particularly during the
first run. Hello is byte-identical within both pairs. The four-exit binary
is byte-identical in the second pair. Both help gauge noise.

- Compile from checked input through receipt of flat bytes. Two
  persistent test VMs start fresh compiler cells, alternating the first
  variant and rotating the order of programs. Include SDK and reply
  transport, exclude front end, boot, Source cache and verification
  time. Require each reply to match that variant's original link.
- Time ten million calls with the guest counter, cycling through four
  exits and checking the sum. The QUIC vector runs both endpoints,
  transfers 8 MiB and checks every byte. Batch is packets per turn.
  These and Hello run in fresh incognito boots.
- Reuse the [prebuilt execution test](../../tests/compiler/execution.py)
  for Hello, Home through first frame including VM startup, then Sketch
  through the 512 × 512 canvas after push. Use a fresh 512 MiB disk
  each time, offscreen and offline. In its raw JSON the slot named
  `C` holds the candidate native files. The summary calls it `one`.

| Workload | First baseline | All frames | Second baseline | Above 16 B |
|---|---:|---:|---:|---:|
| Compile Hello, ms | 8.56 (4.68–33.17) | 7.35 (4.13–45.95) | 3.41 (2.97–4.21) | 3.64 (3.29–4.45) |
| Compile QUIC, ms | 174.5 (150.5–263.0) | 173.4 (153.2–232.6) | 99.8 (93.7–113.1) | 98.7 (95.1–112.3) |
| Compile Sketch, ms | 168.7 (148.5–299.6) | 160.4 (141.2–252.4) | 92.1 (87.3–106.4) | 91.2 (88.8–96.5) |
| Compile Home, ms | 761.6 (721.5–1075.8) | 830.9 (691.5–1171.5) | 436.5 (426.5–491.6) | 446.0 (431.1–486.1) |
| Four exits, ns/call | 1.897 (1.489–2.580) | 2.117 (1.945–2.692) | 1.405 (1.282–1.477) | 1.441 (1.257–1.524) |
| QUIC batch 1, ms | 549.9 (488.7–571.9) | 532.6 (487.6–561.5) | 318.6 (307.8–341.4) | 307.0 (297.3–318.5) |
| QUIC batch 8, ms | 500.9 (462.4–569.7) | 507.7 (447.7–534.6) | 293.1 (283.7–314.2) | 287.6 (274.8–300.3) |
| Hello sync, ns/op | 1588.0 (1140.0–1678.0) | 1568.0 (1159.0–1767.0) | 1130.0 (1058.0–1240.0) | 1144.0 (1062.0–1199.0) |
| Hello batch, ns/op | 8.5 (6.0–10.0) | 8.0 (5.0–10.0) | 5.0 (5.0–7.0) | 5.0 (5.0–6.0) |
| Home, ms | 610.7 (521.0–758.5) | 635.7 (496.2–716.4) | 493.7 (480.8–549.9) | 496.2 (478.4–538.4) |
| Sketch, ms | 116.4 (71.4–171.8) | 152.0 (67.2–184.0) | 101.7 (49.9–144.1) | 139.9 (51.7–159.9) |

For the restricted variant the median **paired** compile changes were
+0.19 ms (Hello), −0.48 ms (QUIC), −0.29 ms (Sketch) and +5.58 ms
(Home). The four-exit loop with all frames took
0.22 ns/call longer by difference of medians in the first run. The ranges
overlap. The restricted variant avoids that branch by construction.

**Hold production adoption pending Sketch timings.** Both comparisons
exceeded the plan's proposed 10% median execution budget. In the second,
the median paired change was +9.42 ms. A quieter repeat with the same
files gave 52.7 (48.1–164.7) → 101.2 (49.9–145.0) ms, paired +44.2 ms.
The clusters are about one [80 ms observer sleep](../../tests/desktop/recovery.py)
apart. The standard test doesn't record how many checks it makes.

Repeat ten pairs with just the canvas sleep shortened to 2 ms and
[record](../../tools/executable-pages/size/frames.py) both the number
of checks and the CLI's load-to-first-frame interval. The canvas took
65.0 (57.0–79.3) → 67.5 (47.6–78.4) ms, paired −1.08 ms. Checks
ranged from one to three and one to four respectively, median one
in both. First frame took 44.2 (32.5–51.1) → 39.4 (24.5–50.5) ms.
These results are sensitive to observation. They establish neither a
speedup nor execution parity. Time the canvas event directly in the
guest before landing the emitter change. Run the full native suite
there too. No Pi or web timings here.

Both variants passed the existing inline return, large frame and tail
fixtures, explicit printers and deliberate index, slice, buffer,
overflow, division and atomic precedence failures. Check the expected
output before the fault and the fault class. The branch comparison
below also checks paths these cases don't execute.

## Reproduce

Use a disposable checkout of this PR with the history of `be30376c`.
The [driver](../../tools/executable-pages/size/run.py) uses the compiler
suite's build directories. Run alone, from the root, with assertions on.

```sh
gmake -j10
./run.sh incognito=1 _build/tests/hello.bin
d=tools/executable-pages/size
python3 -Bu "$d/run.py" > _build/size.log
python3 -B "$d/census.py" _build/size.log
python3 -Bu "$d/run.py" --large prototype collect fixtures timings bench execute > _build/large.log
python3 -Bu "$d/run.py" --large execute > _build/repeat.log
python3 -Bu "$d/frames.py" > _build/frames.log
python3 -B "$d/census.py" --large _build/large.log _build/repeat.log _build/frames.log
```

The measured tree is `70b766f900328cf647412004bda7e9c11e72cbfe`.
The driver accepts individual steps in order, `prepare prototype collect historical
fixtures timings bench execute`. The second run replaces the first candidate outputs in `_build/size`.
For example, use `llvm-objdump -dr _build/size/sys.quic.base.o` to see
unfixed calls and diagnostic arguments. Compare `sys.quic.one.o` and
`sys.quic.c.map`. The C source is
`_build/native/suite/sys.quic.control.c`.

- Apple M5 Max Mac17,7, 18 logical CPUs, 128 GiB, macOS 27.2
  (26B123), 16 KiB host pages. Homebrew LLVM 23.1.5, ordinary
  `-O2` cell flags. Virtualization.framework, four vCPUs, 2 GiB,
  EL0 without nesting, Linux 7.3.3 with 4 KiB pages, Mac target
  `0x001097fb`. Kernel SHA-256
  `bb03cd07e0da60a60aefcce0af1f5fd4adcb10a4cd0d7da6927e3b8d18ccb879`.
- Take checked input from the existing [instance exporter](../../tools/executable-pages/groups/instances.inc)
  and require byte equality with the stock export. Reuse the same
  runtime and 30 pinned objects for both native builds. Require each
  G link to match no-relaxation LLD with unmerged input constants,
  check the header independently and compare the full program trailer
  with the ordinary C build. Exclude debug, symbol and relocation
  records from all byte totals.
- The prototype changes only a copy of `src/sys/compiler/arm64.g`
  below `_build`. Keep the normal test cell. Build the second with the
  same Makefile options. [Check](../../tools/executable-pages/size/census.py)
  every replacement against the first restore through RET, decode
  the new branch, translate every old branch destination and relocation
  through the removed words and compare all remaining instructions
  and pool bytes. A literal addend moves with the end of the code.
