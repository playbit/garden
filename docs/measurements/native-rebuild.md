# 2026-12-22, rebuilding the G compiler, time and peak memory

Run `python3 -Bu tests/compiler/selfhost.py --measure` after `gmake`.
The compiler sources are from `991ce32d3`. The host was an Apple M5
Max running macOS 27.2 with 16 KiB pages. Homebrew Clang 23.1.5
built the seed and support objects. Each request used a fresh,
non-nested Linux 7.3.3 VM with four CPUs, 2 GiB and 4 KiB pages.
The Mac target was `armv8.2-a+fp16+dotprod+rcpc+crypto`.

## Rebuild trace

The host froze the closure of `tests.compiler.scan.main` once per
revision. Each row used the previous output to compile the requested
source from scratch. The seed is a C-built G program. The only edit
selects MOVZ Wd for 42 in place of MOVZ Xd. Writing Wd clears the
upper half. The probe changed one instruction. Between the first
and second builds after each switch, 38 instructions changed width.
Rollback restored the complete original executable.

Times run from sending the request to receiving the entire flat
binary. They include transport, reading the snapshot, parsing,
checking, specialization, code generation and linking. They exclude
host import, VM boot, the separate instruction probes and installation.

The [test image](../../tests/compiler/rss.c) records Linux peak RSS
for the compiler and init at exit and for Bedrock at each reap.
The guest column adds the three process peaks through the final reap.
It bounds the build's user-space resident set from above. Peaks can
occur at different times and shared pages can count more than once.
The [inherited RSS caveat](native-bootstrap.md#fresh-cell-cost)
also applies. Neither column measures kernel or host memory.

| Compiler | Result | Bytes | ms | Compiler KiB | Guest KiB |
|---|---|---:|---:|---:|---:|
| seed | stock1 | 2,030,432 | 913.96 | 100,300 | 126,992 |
| stock1 | stock2 | 2,030,432 | 2,099.50 | 100,488 | 127,580 |
| stock2 | stock3 | 2,030,432 | 2,159.77 | 100,592 | 127,528 |
| stock3 | edited1 | 2,030,480 | 2,122.59 | 100,664 | 127,732 |
| edited1 | edited2 | 2,030,480 | 2,116.47 | 100,608 | 127,532 |
| edited2 | edited3 | 2,030,480 | 2,106.80 | 100,680 | 127,748 |
| edited3 | restore1 | 2,030,432 | 2,111.43 | 100,556 | 127,604 |
| restore1 | restore2 | 2,030,432 | 2,114.61 | 100,656 | 127,584 |

| Complete outputs | SHA-256 |
|---|---|
| stock1, stock2, stock3, restore2 | `4276e82bdd6296c7cff4580494d54e05a257d4c62e3fb82d5be0f78efa53b7b9` |
| edited1 | `b513493f327b6ddf6759e92649b60c71fd9a798528cf95d5583a5fbe4e903722` |
| edited2, edited3 | `789244bee999b64265cb60fde88c4da1c80fa4bac368e523c037a88c0c76f6b6` |
| restore1 | `e5e3c0852ce921af96899294bfe1966025ec8522ad6da58087af527fbfcbdff0` |

## Paired builds

After one warm-up pair per revision, the seed and the corresponding
third stage alternated order for ten pairs per revision. All 40
measured builds reproduced their expected bytes. On edited source,
the seed reproduces edited1 and the edited compiler reproduces edited3.
Each cell gives the median and range. This compares two builds of the
G compiler on the private test port. The installed Source path and
cache admission are outside the experiment.

| Source | Compiler | ms | Compiler KiB | Guest KiB |
|---|---|---:|---:|---:|
| stock | stage 3 | 2,126.96 (2,115.32–2,132.63) | 100,596 (100,456–100,680) | 127,604 (127,284–127,740) |
| stock | seed | 921.49 (920.45–925.61) | 100,268 (100,196–100,400) | 127,064 (126,932–127,248) |
| edited | stage 3 | 2,125.01 (2,117.54–2,133.52) | 100,612 (100,508–100,680) | 127,540 (127,436–127,772) |
| edited | seed | 926.84 (923.50–930.59) | 100,318 (100,204–100,404) | 127,082 (126,836–127,180) |

## Inputs

The stock snapshot root was
`b296181013919f9ef9d8c7a5f03c8b6a1faf970a96f4403bd66b6af0ed9cba2a`
and the edited root was
`65baaa2a86db9d4836bdc7a3755e97c9f02aae72f6396cb722f87d14d4770100`.
The requests include the target, runtime page and ordered SDK bundle.
The [30 support objects](native-source.md#rebuild-trace) still apply.
The host supplied the runner, kernel, measurement initramfs, cell
launcher, init and seed. No Source cell or compiler service job
participated in the rebuilds.

| Input | Bytes | SHA-256 |
|---|---:|---|
| seed | 1,789,140 | `33828ece7525c9ebecf981e196344d72f2007474175c7a5c3aadfe705996b896` |
| image | 149,267,968 | `9535cdce033e339c699dcc357d4f0b0a70c79f4e924b658ca6ac790b6c2f1647` |
| target | 34 | `f0e2af3429f9a1ddb5ba0a30cc54e507d545457b78f87ff6f5326ce848d889c0` |
| page | 703 | `71d6fc4a97f3ade34168ed1bfe3464390bb97a7aefa2129960b6953a13164c1c` |
| sdk | 631,372 | `15f038978540a937d0b7b4f67e7d69dbc52f7970818b2b4bef411bfabb27ad60` |
| stock | 3,348,650 | `639dec6b2f49407e6a7dd5cbbd71d26aaa49586053b8fa3e332c1f30e802097b` |
| edited | 3,348,686 | `2e0818fe99854da2a366cf0094bf18576e99a6555b423f40c75fc74192dd02e5` |
| probe | 637,388 | `5d6fd5b78e5e49114f96b4c3230a3734404bfcd2e279fb4ee47d328681fa7c2e` |
