# 2026-12-29, an installation's key without a Linux service, ms, ns and bytes

**Boot time did not change by more than its spread: Source was ready 4.0 ms
sooner at the median of 40 pairs, quartiles −9.8 to 4.3 ms. The boot archive
is 59,904 bytes smaller.** Before, Bedrock started a Linux process that read
the installation's key and sent init a preface. After, Bedrock reads the key
and sends init one message ([verified installations](../source-build.md#verified-installations)).

## Setup

"Before" is `46b4f4423`, "after" is `f0538f3e9` on top of it. pbmini1, a Mac
mini (M4 Pro, 14 cores, macOS 27.0.1, 16 KiB pages), EL0, Linux 7.3.3 with
4 KiB pages, no nesting, four vCPUs and 2,048 MiB. Other people's builds ran
on the Mac throughout. The load average was 38 during the boots and 17 during
hello, so read the pairs and not the absolute times.

## Boot

One warm-up pair, then 40 pairs that swapped which tree went first. Each boot
had a fresh 1 GiB disk and profile, the gateway, Source and init, and was a
verified installation with a new key. Time runs from the start of `vzrun` to
Source's line that its graph is ready.

| | Before | After |
|---|---:|---:|
| Median, ms | 326.2 | 326.4 |
| Least to most, ms | 308.0 to 385.5 | 305.6 to 435.5 |

Bedrock reported the same room for cells on both sides, about 1,768 MiB. That
line counts whole MiB, so it does not show what the process used.

## Hello

Ten runs of each, alternated.

| | Before | After |
|---|---:|---:|
| Synchronous NOP, median ns | 1,315 (1,205 to 1,401) | 1,294.5 (1,200 to 1,335) |
| Batched NOP, median ns | 6 (6 to 10) | 6 (6 to 7) |

## Size

| Bytes | Before | After |
|---|---:|---:|
| `initramfs.cpio` | 165,037,568 | 164,977,664 |
| `loader.cpio`, in Garden.app | 7,565,824 | 7,507,968 |
| Source | 1,297,016 | 1,295,160 |
| Init | 185,216 | 184,160 |
| Bedrock | 486,464 | 486,856 |

An image that omits its compiler is 162,818,560 bytes, 2,159,104 fewer than
the same image with it. A build no longer unpacks the guest LLVM package,
34 MiB on disk. The compiler and the number of its jobs are the same.
