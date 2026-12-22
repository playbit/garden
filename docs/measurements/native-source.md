# 2026-12-22 · G compiler from stored source

At `018e6ca58` the compiler built from G source reproduced itself and
compiled Home in an offline test instance with the full graph loaded.
The installed image still uses the Linux compiler service.

Use the [native compiler recipes](../running.md#native-g-compiler).
The Mac runs used an Apple M5 Max, macOS 27.2, 16 KiB host pages and
non-nested Linux 7.3.3 VMs with 4 KiB pages, four CPUs and 2 GiB.
The Mac target uses `armv8.2-a+fp16+dotprod+rcpc+crypto`, the web
target `armv8-a+crypto+crc+lse`. Other VM tests ran concurrently.

## Rebuild trace

Run `python3 -Bu tests/compiler/selfhost.py`. Each row builds
`tests.compiler.scan.main` in a fresh cell. The timer starts after
boot and includes the request and receipt of executable bytes.
The [RSS bound](native-bootstrap.md#fresh-cell-cost) includes the
subsequent instruction probe. Each stage ran once. The host imported
the source and froze the stock and edited closures before the loop.
The loop had no build port and submitted no Linux compiler jobs.

| Running compiler | Output | Bytes | ms | Peak KiB |
|---|---|---:|---:|---:|
| C-built G seed | stock1 | 1,939,808 | 905.11 | 102,096 |
| stock1 | stock2 | 1,939,808 | 2,121.06 | 102,288 |
| stock2 | stock3 | 1,939,808 | 2,131.93 | 102,304 |
| stock3 | edited1 | 1,939,856 | 2,116.68 | 102,240 |
| edited1 | edited2 | 1,939,856 | 2,107.11 | 102,292 |
| edited2 | edited3 | 1,939,856 | 2,112.92 | 102,224 |
| edited3 | restore1 | 1,939,808 | 2,132.81 | 102,268 |
| restore1 | restore2 | 1,939,808 | 2,137.32 | 102,288 |

The edit selects a 32-bit MOVZ for 42. The probe changed one width
bit. Between the first two builds after each change, 33 instructions
changed width. The second and third builds matched in full for both
revisions. Restoring the original source restored the original bytes.

| Complete outputs | SHA-256 |
|---|---|
| stock1, stock2, stock3, restore2 | `659984ecb078b45edf649e304718e2b2387b2f47620e59400cf2fa07b41cc453` |
| edited1 | `71e3af807ddce90d4fe68f3548785b47e95f37fa42675f802cc4080a03a7f760` |
| edited2, edited3 | `1cc3c62a93b568f36b9ac28bb2857c9971a539a3f944d23de2bd88b6dcb2cef8` |
| restore1 | `12d2d1442a9107f82bb030e7ca3586ed8277349e197a6956389d792a8f9928a0` |

| Input | Bytes | SHA-256 |
|---|---:|---|
| seed | 1,735,132 | `60725ef00f0f862a30dfbe2ec14d833d49dcb354c3bac59a8213bbe1b76b5cf8` |
| image | 153,119,232 | `e3a81e6712cf0f603a3c165ecc802104bee9662ddced9cf82d37700531b0fdcf` |
| target | 34 | `f0e2af3429f9a1ddb5ba0a30cc54e507d545457b78f87ff6f5326ce848d889c0` |
| page | 703 | `71d6fc4a97f3ade34168ed1bfe3464390bb97a7aefa2129960b6953a13164c1c` |
| sdk | 631,132 | `e63e8c54d8170904ad93342aea8933f567a3189e689111c8865139194cc9ecdf` |
| stock | 3,203,954 | `e9c7b8545a98328003fcff56e6bcde5f6a4a946b50aecba010ee2bae52940825` |
| edited | 3,203,990 | `de97c0f317def6645b30f192b22d6a98724156a8aa801b2019fcd1c7822d0bba` |
| probe | 637,148 | `abb8bbdfe7fe8d5fe09f5a8face38d12ac6cf1e897f83a8860e32f1090accc7a` |

The image row is the measurement initramfs. Stock, edited and probe
are requests, including their target and support bytes. The SDK
contains 30 relocatable objects. The linker selects the required
sections. `tests/compiler/linker.mk` writes the ordered manifests
`objects` and `support` under `_build/native/linker/`.

| Origin | Prebuilt inputs |
|---|---|
| Cell C | assets, binary_cache, div, hcall, heap, inventory, kv, mem, obj, record, record_extent, replica, space, stack, window |
| Library C | sha256, aes, kv, kvt, kvts, schema, civil |
| Native support C | hello (support.o), stack, codec, persist, coro |
| Assembly | cell/start.S with CELL_RUNTIME_LINK, cell/task.S, tests/compiler/context.S |

The host also supplied the kernel, Bedrock, init, cell launcher,
test transport and initial compiler. The runtime page was pinned
separately. This rebuild does not replace any of those components.

## Coverage

Each of the six source-built stages matched 1,532 application images
under the revision's instruction rule, 450 program hashes, 1,059
function hashes and 65 first diagnostics and sites. For each revision
the execution suite checked 678 normal exits and 36 fault sites on
each profile. The stages also ran the lexer, parser, malformed record
and binding tests.

Run `python3 -Bu tests/compiler/corpus.py --compiler _build/native/selfhost/stock3.bin`.
The host imports the graph. Each candidate job receives only the
closure and target support. It uses no C checker, checked-function
exporter, C emitter or LLVM. Control builds and comparisons are separate.

| Target | First refusals and sites | Linked | Trailers compared | Ran |
|---|---:|---:|---:|---:|
| Mac | 4 | 516 | 275 | 368 |
| Web cross-link | 4 | 516 | 275 | 0 |

Runs and trailer comparisons overlap the links. The refusals cover a
loan, two persistent program launches and a 65th stack. A separate
Chromium run built and ran Hello in the web VM. It submitted one
frozen-source job, zero Linux compiler jobs and exited with status 0.

The full C control in `tests/compiler/suite.py` matched 69 check-only
reports and 219 expected diagnostics, including the four cases above.
Those counts include whole files and trees. A rooted pack can omit
unreachable declarations that the file checker diagnoses. The G tests
do not establish parity on that full set.

## Disposable Source image

`tests/compiler/source.py` built Home (1,956,720 bytes) and the compiler
(1,939,808 bytes) with the graph resident. The compiler matched stock3.
Both repeated after reboot without a job. The candidate Source binary
including the compiler and support was 3,523,416 bytes. Its toolchain
identity was `04e82efd88d56a4bc0936567e822c3f251a6666b8b9195471d3c65f0c8b20838`.
The C parent still checks admission data and the selected runtime uses
checked input. The service participates in startup.

A deliberately incompatible compiler refused the edited app. The test
runner restored the previous compiler and reader on the same disk.
The restored compiler rebuilt the edit, printed the new byte and
advanced the saved counter from 1 to 2. A separate restart ran a
prepared binary with the build port disabled. The preparation suite
covered four typed start pairings and nine launcher/editor pairings
with four boots per pairing. These exercises use a host to select the
image. Physical foundation recovery remains untested.

## Builds through Source

Run `python3 -Bu tests/compiler/compare.py`. These samples used the
candidate at `71ae522b2`, before the last loan and program checks.
They do not establish the final revision's switch costs. The graph was
frozen once, then restored to a disposable disk with the same profile
key. Both compilers used the same program keys and produced identical
140-byte program trailers. Each compiler reproduced its own bytes.
The installed compiler used the Linux worker. The test Source ran a
G child for each miss. Each hit required zero jobs.

The timer spans the CLI request, receiving the file, hashing and checking
the result. After a warm-up, alternate compilers and rotate the order of
programs. Each cell below gives the median and range of ten observations
in milliseconds. The first hit starts on a boot with the authenticated
cache from warm-up. Repeat is the next request in that boot.

| Program | Compiler | Miss | First hit | Repeat | Bytes |
|---|---|---:|---:|---:|---:|
| Hello | installed | 1,115.3 (1,059.5–1,205.6) | 285.2 (255.2–319.4) | 258.9 (255.9–278.2) | 61,918 |
| Hello | frozen | 790.7 (756.2–880.1) | 293.5 (253.7–317.4) | 259.2 (250.9–303.7) | 25,152 |
| Home | installed | 59,340.9 (56,491.3–65,683.0) | 323.7 (290.2–353.2) | 293.2 (284.1–311.7) | 2,281,724 |
| Home | frozen | 1,659.5 (1,607.7–1,923.8) | 314.7 (288.2–384.9) | 285.9 (279.7–331.7) | 1,956,720 |

The candidate Source binary was 3,520,960 bytes. Its measurement
initramfs was 120,149,504 bytes, including the startup service.
The installed build tree was rebuilt during the run. The installed
initramfs at the end was 153,119,232 bytes. The installed compiler
and both control outputs were unchanged. Candidate child RSS bounds
in KiB were 52,214 (49,240–55,248) for Hello and 100,150
(100,096–100,288) for Home.
They include inherited pages. There is no simultaneous whole-build
resident peak or breakdown by compiler phase in these samples.

| Input | Digest |
|---|---|
| Imported tree | `71c176e2b5fae896cbb90762494eef2a9ff410848732bef00cb4c3382cf5d691` |
| Candidate toolchain | `6ec591eea505e425af08e0eac50d832ffb5c05fe33d1aa3cdcd56a823af38dbe` |
| Hello program | `67ca3af8f1dcaff7b6368606174f5747adc1b1211cce0169a471c22d4256bb4b` |
| Home program | `6271782549046c944710d462e299b0acb94951ef5ed8c037eba96eb70b301368` |

## First frame and Hello execution

Run `python3 -Bu tests/compiler/execution.py --source` after the source
corpus. These trials used the application images at `018e6ca58`. Alternate the complete sets of prebuilt apps. Compare the 140-byte
program trailers before booting. Each Home trial uses its backend's
Gateway and GPU with the same Source. Home time includes VM boot. Sketch
time starts after pushing the bytes and includes waiting for a 512 × 512
image. Hello uses guest clocks. Exclude warm-up and report the median
and range of ten trials per column.

| Workload | C | G source | Change in median |
|---|---:|---:|---:|
| Hello sync, ns | 1,122.5 (1,105.0–1,158.0) | 1,132.5 (1,109.0–1,153.0) | +0.9% |
| Hello batch, ns | 5.5 (5.0–6.0) | 5.0 (5.0–6.0) | -9.1% |
| Home, ms | 457.7 (441.0–494.9) | 462.2 (445.9–475.3) | +1.0% |
| Sketch, ms | 144.5 (52.7–160.6) | 90.5 (47.7–149.1) | -37.3% |

Home and Hello build medians met the proposed time budgets in the
earlier comparison. No execution median exceeded the proposed 10%
regression limit. Sketch times clustered near two different values
on both paths. The median alone does not establish a consistent gain.

The default stays unchanged. Repeat the build comparison on the
revision proposed for integration, measure the whole build and its
phases, and review the trusted path separately. Neither this run nor
the compiler rollback test exercises a failed Bedrock trial on a device.
