# 2026-12-29, the programs out of the development image, bytes and boot time

`_build/initramfs.cpio` carried every program under `/apps` and `/tests`,
though an ordinary boot reads the ones it names from the share. It now
holds Bedrock, the cell launcher, the compiler with its grants and the
system assets.

| | Before | After |
|---|---:|---:|
| Entries listed | 589 | 16 |
| `initramfs.cpio`, bytes | 165,423,616 | 3,146,752 |
| `loader.cpio`, bytes | 7,570,944 | 7,570,432 |
| `channel_boot` from `run.sh` to exit, median | 0.45 s | 0.36 s |
| Range of 12 | 0.37 to 0.67 s | 0.31 to 0.51 s |
| The same with `sealed=1`, median | | 0.40 s (0.32 to 0.53) |

The image no longer waits for a program. From an empty `_build` with the
downloads in place, `gmake -j6 _build/initramfs.cpio` took 211 s, 140 s of
user and 60 s of system time.

[M5 Max](README.md#november-2026-mac-setups), Garden VM with four vCPUs
and 2,048 MiB. Load average was about 140 from other work, so elapsed
times are upper bounds. `channel_boot.g.bin` had the same bytes in both
checkouts, and the boots took turns. Before is main at ae23c3ed5 with
[PR 976](https://github.com/playbit/garden/pull/976), which leaves the
image as it was.

```sh
./run.sh _build/tests/channel_boot.g.bin
./run.sh sealed=1 _build/tests/channel_boot.g.bin
```
