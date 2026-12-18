# 2026-12-17, native G app compilation at N6 and N7

**A verified local hit won all 160 pairs across two runs.** In the
[latest run](#repeat-after-merging-live-program-selection) the median
penalty for a miss ranged from 385 ms for a one-print program to
855 ms for Home. Even the fastest build of each program took longer
than its slowest first hit. These
measurements support keeping local reuse. They say nothing about remote
transfer costs or how much a compiler already resident in memory could save.

## Time from request to verified executable

Run `python3 -Bu tests/compiler/measure.py` after `gmake` at `19a61f15`
(compiler at `ead67214`). We used the [same protocol and machine](native-apps.md#from-request-to-verified-bytes)
as the two earlier runs. Restore a disposable offline store for each
set of builds and a copy with authenticated binaries for each set of
hits. After seeding and one warm-up, alternate the order for ten pairs
per workload. Require byte identity and exactly one native job per
miss, zero per hit. Other guest tests ran concurrently. Compare within
each pair. The three runs differ in host load and compiler revision.

Cells give median and range. The first hit is the first request for
that program since boot. The immediate repeat is on the same boot.
Extra time is the paired miss minus first hit. RSS is peak resident
memory of the compiler child, including inherited pages and excluding
the Source parent and checker. File sizes include support and trailers.

| Program | Build ms | First hit ms | Repeat ms | Extra ms | Peak child RSS MiB | Native bytes | C bytes |
|---|---:|---:|---:|---:|---:|---:|---:|
| probe.main | 605.5 (570.2–637.4) | 207.7 (194.9–233.2) | 204.2 (196.8–208.2) | 398.0 (367.0–417.7) | 46.3 (40.6–46.5) | 14,660 | 58,090 |
| tests.hello.main | 610.1 (564.6–641.6) | 205.2 (191.1–241.1) | 199.8 (192.9–228.8) | 401.4 (370.6–415.3) | 45.5 (40.5–46.5) | 25,184 | 61,822 |
| sys.vault.main | 657.2 (648.0–706.3) | 211.4 (200.8–242.0) | 203.5 (197.6–220.1) | 451.2 (436.5–468.2) | 43.3 (40.6–46.5) | 336,144 | 240,244 |
| sys.gpu.main | 617.3 (588.0–699.7) | 207.7 (196.3–225.9) | 206.1 (192.0–214.2) | 409.5 (385.2–473.7) | 42.8 (40.6–46.5) | 146,432 | 103,524 |
| sys.quic.main | 720.0 (678.1–796.9) | 218.1 (197.5–241.3) | 207.8 (196.1–217.1) | 501.5 (459.6–555.6) | 42.7 (40.5–46.2) | 487,088 | 293,724 |
| sketch.main | 716.1 (662.4–754.5) | 207.9 (200.2–253.1) | 211.9 (199.1–222.9) | 505.3 (462.2–524.4) | 43.5 (40.6–44.9) | 554,368 | 437,524 |
| sys.compositor.main | 850.8 (788.4–903.2) | 225.6 (206.4–245.1) | 216.7 (203.7–239.9) | 619.7 (567.1–679.0) | 43.6 (40.6–44.8) | 883,968 | 866,820 |
| sys.home.main | 1,131.8 (1,073.0–1,197.6) | 240.5 (221.2–259.2) | 228.0 (219.1–237.0) | 889.3 (844.1–938.4) | 44.4 (40.6–44.5) | 1,887,376 | 1,996,660 |

The C controls came from the same programs in the paired suite and
a separate build of the probe. All eight 32-byte program identities
matched. The native images are smaller for the probe, Hello and Home.
QUIC has the largest relative increase, about 66%. Code size alone
does not measure execution speed.

The isolated Source binary was 2,024,504 bytes including the checker,
G driver and embedded 623,300-byte SDK. The uncompressed test initramfs
was 114,190,848 bytes. The service still performs its startup handshake.
The measured path includes the CLI, transport, checking on a miss,
linking, publication and verification. It excludes VM boot, source
import and starting the result.

The host was an Apple M5 Max Mac17,7 with 18 logical CPUs, 128 GiB,
16 KiB pages and macOS 27.2 (26B123). Virtualization.framework ran
four vCPUs, 2,048 MiB, EL0 cells and a 512 MiB disk without nesting.
Linux 7.3.3 used 4 KiB pages. Mac ISA was `0x001097fb`.

| Input | SHA-256 |
|---|---|
| Kernel | `bb03cd07e0da60a60aefcce0af1f5fd4adcb10a4cd0d7da6927e3b8d18ccb879` |
| Imported commit including probe | `08b0be12cf3aa894ba86ebeec6be1feaab6129c58c0ef3966bd9de93ecd10000` |
| Toolchain T | `2c2275b5e126771cd462f79ef2563c106ff47800f59ba2760447643a05f59859` |
| Test Source | `67bdcfe400c84f7c2475517f11bedd9745d8872276aba55d21205db2fd4aeaea` |

## Repeat after merging live program selection

At `be30376c`, including main through `10cfde9f`, **all 80 verified
first hits were faster again**. The same protocol used ten new pairs
after warm-up. Other suites ran concurrently. The smallest paired
difference was 297.1 ms. For the one-print probe the verified hit
would have to cost another 385 ms at the median to break even, if
the cost of a miss stayed fixed. Home would need another 855 ms.
This compares requests through Source on a local disk. A resident
compiler or remote cache would need separate measurements.

| Program | Build ms | First hit ms | Repeat ms | Extra ms | Peak child RSS MiB | Prebuilt RAM blocks, native / C |
|---|---:|---:|---:|---:|---:|---:|
| probe.main | 593.7 (575.5–620.4) | 203.5 (195.7–289.5) | 204.2 (194.2–274.2) | 385.1 (297.1–408.7) | 46.4 (40.7–46.6) | 1 / 2 |
| tests.hello.main | 597.0 (577.0–613.7) | 202.8 (192.6–264.5) | 200.3 (195.3–265.9) | 388.1 (331.3–417.7) | 45.6 (40.6–46.6) | 1 / 2 |
| sys.vault.main | 647.2 (621.0–702.2) | 210.3 (202.4–242.7) | 207.8 (202.6–220.0) | 438.4 (410.1–471.5) | 43.4 (40.6–46.5) | 3 / 2 |
| sys.gpu.main | 601.4 (581.1–670.9) | 206.6 (196.7–225.9) | 205.7 (196.3–216.7) | 394.6 (372.4–466.2) | 42.8 (40.7–46.5) | 3 / 3 |
| sys.quic.main | 704.7 (678.2–746.3) | 212.2 (201.3–247.6) | 208.0 (202.3–213.3) | 489.8 (470.0–524.2) | 42.7 (40.7–46.4) | 9 / 9 |
| sketch.main | 694.9 (664.6–750.7) | 210.8 (207.4–241.7) | 209.9 (202.7–232.2) | 485.7 (433.9–509.0) | 43.6 (40.6–44.9) | 8 / 7 |
| sys.compositor.main | 825.3 (795.4–859.2) | 219.0 (208.3–242.9) | 217.9 (207.3–276.9) | 609.5 (562.4–646.8) | 43.8 (40.7–44.7) | 47 / 47 |
| sys.home.main | 1,105.4 (1,069.3–1,184.5) | 238.9 (224.9–319.6) | 229.6 (224.9–338.2) | 855.0 (759.7–944.8) | 44.4 (40.6–44.7) | 53 / 52 |

The eight executable lengths from Source and the eight C control
lengths matched the table above. Each pair had the same P. The last
column uses the RAM declaration at byte 8 of each **prebuilt** app
linked by the host. A block is 2 MiB. Home requests one additional
block even though the file shrank. Vault and Sketch also need one more.
These are image requirements. Actual resident data depends on which
pages the running program touches.

The test Source binary was 2,024,848 bytes including 623,300 SDK bytes.
The uncompressed test initramfs was 114,221,056 bytes.

| Input | SHA-256 |
|---|---|
| Imported commit including probe | `df68f4f15eaf5aada0b1a9cabbd4891f56c758976cc8ee99ce187a21c4b8cf25` |
| Toolchain T | `94026465dc3ca006ee3854d42a26adf238833f7862476c86e257c87a61ed402b` |
| Test Source | `202e95f529483a7c132cb5c05b0745e3563f0a5009ecc3d0a3fec697ec243aa7` |

## Prebuilt execution

After the compiler suites finished, we ran
[execution.py](../../tests/compiler/execution.py) twice on the same
Mac using the prebuilt apps from the N6 runs above. Each run used one
warm-up pair and ten measured pairs, alternating which backend ran
first. Hello used the guest clocks in a fresh incognito boot. Each
desktop had a separate 512 MiB disk, no network, a common Source
binary and its backend's Home, Gateway, GPU and Sketch.

Home timing includes the CLI boot request and VM startup through
`home: on screen`. Sketch timing starts after pushing the exact app
bytes. It includes starting the client, receiving the first frame
and observing the 512 × 512 image through the CLI. Neither measurement
isolates the cost of executing a single function.

| Run | Workload | Native median (range) | C median (range) | Change in median |
|---|---|---:|---:|---:|
| 1 | Hello sync, ns/op | 1,107.5 (1,102–1,112) | 1,111.5 (1,107–1,117) | −0.4% |
| 1 | Hello batch, ns/op | 5 (5–5) | 5 (5–5) | 0% |
| 1 | Home, ms | 454.6 (446.1–463.0) | 451.9 (441.1–462.2) | +0.6% |
| 1 | Sketch, ms | 53.0 (46.6–66.7) | 63.4 (48.4–968.9) | −16.5% |
| 2 | Hello sync, ns/op | 1,115 (1,098–1,123) | 1,112 (1,105–1,120) | +0.3% |
| 2 | Hello batch, ns/op | 5 (5–5) | 5 (5–5) | 0% |
| 2 | Home, ms | 457.8 (442.3–513.3) | 454.7 (436.5–470.6) | +0.7% |
| 2 | Sketch, ms | 55.7 (48.7–149.3) | 52.5 (49.4–144.2) | +6.1% |

We repeated the run because the second C Sketch sample took 968.9 ms.
We retained that observation. The direction of the Sketch difference
changed on repeat, so we cannot claim a speedup. Both runs stayed
within the proposed 10% median execution budget for these workloads.
The [earlier Hello batch regression](native-apps.md#payload-and-generated-code)
did not recur at whole-nanosecond precision.

These results do not qualify a default switch. They omit a paired
cold-build comparison with LLVM, per-pass costs, compiler scratch peaks,
committed app memory and physical hardware measurements. The existing
compiler remains selected.

## N6 and N7 coverage

Use the [native compiler recipe](../running.md#native-g-compiler)
at `be30376c` (main through `10cfde9f`). Count each case once,
regardless of how many images or boots exercise it. A run here
means the case met its expected observations, which can include a
fault, refusal, restart or a program staying on screen.

| Cases | Diagnostic | Check only | Linked without an execution result | Ran |
|---|---:|---:|---:|---:|
| Language files | 134 | 1 | 22 | 80 |
| Source tree fixtures | 72 | 67 | 28 | 0 |
| Garden entries | 0 | 0 | 86 | 202 |
| Scalar, float and byte operations | 0 | 0 | 0 | 29 |
| Memory and tasks | 0 | 0 | 0 | 23 |
| Layout and scale | 1 | 0 | 0 | 31 |
| Model fixtures | 0 | 0 | 0 | 2 |
| **778 total** | **207** | **68** | **136** | **367** |

All 503 positive cases linked. No unsupported operations or failed
cases remained. The 136 include programs without a recorded run and
four whose real model asset was unavailable. The latter stopped at
admission as expected. Two additional cases use a small synthetic
GGUF to run the header and tokenizer checks. They do not test inference.

- Hello submitted 2,000,009 ring slots and rang 1,001,009 doorbells
  in each instrumented run, including four clock reads. Both versions
  completed one million individual NOPs and 1,000 batches of 1,000.
- The Mac runs cover 236 individual cases, 10 migration entries and
  121 entries in grouped scenarios. The groups include mixed-backend
  starts, Home, Sketch, input, recovery and storage. A separate probe
  started a parameterless worker and a worker taking an empty byte
  array. All four C/native pairings refused the swapped argument
  types and ran each correctly typed worker exactly once.
- The G linker matched host LLD byte for byte on 503 Mac and 503 web
  links with the same generated functions, object order and unmerged
  literals. The test separately checked the header and exercised the
  Mac scenarios again. It rejected 59 malformed inputs and tested
  exact fit at the 4 MiB limit. A 4,055,433-byte object with at least
  7,000 functions linked to a 1,503,008-byte image that ran Hello.
  Stock and edited runtime pages for both targets
  started Hello with four distinct runtime digests.
- In the isolated Source image P stayed fixed across three toolchain
  identities. Repeating the same request started zero compiler jobs.
  Runtime changes invalidated linked builds and the incompatible
  runtime was refused. Both Source tests exercised collection, rollback
  and offline restart. Chrome Canary 148 compiled and ran Hello with
  one native job and zero LLVM jobs. The browser test covers Hello.
  The full set of web images was checked by linking. No Pi was available.

### Placement and relocation

After separating site and target resolution from instruction encoding
in `4b144380`, we re-exported all 288 Garden entries. Only the two
programs that compile the linker changed their checked input. We
rebuilt both controls and compared all 503 freshly generated objects
with the corresponding N6 outputs, using the new pair for those two.

For this run we sent each [link request](../../tests/compiler/linker.py)
to both `be30376c` and `4b144380` compiler cells. The two returned
identical bytes for 1,022 successful requests, including the 503 Mac
and 503 web images, and matched the expected diagnostics for 62
refusals. Those include the 59 malformed cases above and three
interface checks. The host LLD comparison and all 367 Mac scenarios
passed again. The disposable Mac Source binary grew by 48 bytes to
2,024,896. Build timings above use the earlier compiler.

This checks that isolating placement preserves the current flat image.
Measuring potential sharing still requires choosing placements before
relocation and testing the resulting code.

## What still links into an app

The native app path generated zero C translation units. The checker
and checked-function exporter are still C. The paired suite invokes the
C emitter separately for its controls. In each native [link map](../../tests/compiler/hello.py),
remove the generated object for that case and take the union of
the remaining input objects. Across the 503 Mac links this leaves
28 objects with live sections.

| Build directory | Objects |
|---|---|
| `_build/native` | `codec.o`, `context.o`, `coro.o`, `persist.o`, `stack.o`, `support.o` |
| `_build/obj/cell` | `assets.o`, `binary_cache.o`, `hcall.o`, `heap.o`, `inventory.o`, `kv.o`, `mem.o`, `obj.o`, `record.o`, `record_extent.o`, `replica.o`, `space.o`, `stack.o`, `start.o`, `task.o`, `window.o` |
| `_build/obj/cell-lib` | `aes.o`, `kv.o`, `kvt.o`, `kvts.o`, `schema.o`, `sha256.o` |

For N7 the [input manifests](../../tests/compiler/linker.mk) supply
30 objects per profile. They substitute the runtime-selecting
`linker/start.o` and also offer `cell/div.o` and `cell-lib/civil.o`.
The G linker consumes the generated sections directly. Host LLD,
objcopy and nm produce the independent reference and symbol addresses.
The disposable Source image omits the LLVM tools. The host build still
uses LLVM to produce the pinned support objects.

The [program suite](../../tests/compiler/suite.py) checks storage
access in 481 paired links and compares the full 140-byte program
trailer against C for 320 entries. Private record operations require
a default-store writer. A mailbox offer alone needs no writer. The
comparison checks the main grant, the nonempty child grants and
namespace names even when the compilers assign different child tags.

Comparing native objects before and after the writer fix
(`bd2e2ac2` to `be30376c`) showed 479 byte-identical objects. The
changes were confined to the 19 private-record cases, two mailbox
offer cases and the three compiler programs whose own source changed.

The direct dependency graph is a separate checked result, described
in [what preparation can reuse](../native_compiler_plan.md#what-ordinary-preparation-can-reuse).
The linked cache helpers serve programs that explicitly call them.
A generated child start does not discover or prepare an executable.

The two SDK manifests each contained 623,176 bytes of input objects.
Counting non-null ELF records before dead section removal gives
1,427 sections and 2,349 symbols per target. These include code,
read-only constants and strings, writable data, zero-fill, relocation
and symbol tables and compiler metadata. Symbols include local,
global and weak bindings, with file, section, function, object and
untyped entries. The [inventory](../../tests/compiler/linker.py) and
`llvm-readelf -rW` give 6,872 relocations per target.

| AArch64 relocation, omitting `R_AARCH64_` | Count |
|---|---:|
| `CALL26`, `JUMP26` | 2,386 and 132 |
| `ADR_PREL_PG_HI21`, `ADD_ABS_LO12_NC` | 1,887 and 1,275 |
| `LDST8_ABS_LO12_NC`, `LDST32_ABS_LO12_NC` | 101 and 766 |
| `LDST64_ABS_LO12_NC`, `LDST128_ABS_LO12_NC` | 294 and 11 |
| `ABS64`, `ABS32` | 19 and 1 |
