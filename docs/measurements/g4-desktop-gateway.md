# 2026-12-12, G desktop with a gateway, offline boot to readiness

The Apple M5 Max (Mac17,7, macOS 27.2, 16 KiB host pages) ran Garden
Linux 7.3.3 with four vCPUs, 2 GiB of RAM, 4 KiB guest pages and EL0
cells with nesting disabled. Other builds and tests shared the Mac.

I staged the [local desktop](../running.md#boot-a-local-g-system) on two
private disks, one at `d2c7bcfd` and one with the G gateway. Each kept
its own pinned init and the same Bedrock. I alternated five pairs of
managed boots, baseline first, on the same runner. All ten completed.

For each boot I timed from launching `garden boot offscreen=1 service=0
network=0 buildport=0 system="$desktop"` to observing `init: G root ready`
in the new console log, polling every 5 ms with the Mac's monotonic clock.
This includes VM startup and Home's first presentation. After readiness
I timed one `garden cells` invocation on the new desktop, including CLI
startup, and halted both desktops through their agent ports.

| Desktop | Boot to ready in ms | Median in ms |
|---|---|---:|
| Sample Home | 394, 392, 391, 382, 382 | 391 |
| Live Home | 460, 455, 430, 419, 419 | 430 |

The median increased by 39 ms. This comparison includes starting another
cell, sharing the scene and drawing different content. The five cell
listings took 10.9, 11.6, 17.4, 13.6 and 8.9 ms (median 11.6 ms).
Each gateway reported six inspection calls averaging 3 µs.

| Staged program | Before, bytes | After, bytes |
|---|---:|---:|
| Root | 82,636 | 87,500 |
| Gateway | — | 349,508 |
| GPU relay | 104,580 | 104,580 |
| Home | 1,333,188 | 1,333,524 |

A separate incognito `tests/hello` boot on each image measured 1,410 ns
before and 1,193 ns after per synchronous round trip, and 7 ns per batched
operation on both. These single smoke runs do not establish a timing trend.
