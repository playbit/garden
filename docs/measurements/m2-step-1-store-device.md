# 2026-11-06, M2 step 1, the store device and the entropy device

The Garden image gained the block layer, virtio-blk, devtmpfs and the
virtio entropy driver (linux/garden.config); `vzrun` attaches
`_build/store.img` as a virtio-blk disk and always attaches a virtio
entropy device; `sv` mounts devtmpfs on `/dev`, opens `/dev/vda` and
prints its size (docs/m2.md 8, step 1). Same machine as the M1 entries:
Mac M5 Max, macOS 27.2, the Garden image nested under
Virtualization.framework, 4 vCPUs, now 2 GiB.

| Run | Result |
|---|---|
| `apps/hello` alone, 3 runs | 28,946, 28,744 and 28,805 ns per sync round trip, 31 ns batched, 1,001,033 exits: unchanged |
| `apps/channel` beside `apps/wait` | 59 exits, 5 ms: unchanged |
| the kernel `Image` | 4,114,440 bytes (3,913,736 before) |
| `_build/store.img` | 17,181,966,336 bytes apparent, 0 KiB on disk (sparse) |
| boot to `Run /init`: console only, no share, no disk, no entropy | 17.3 ms, the M1 number |
| each virtio device attached: share, disk or entropy | about 8.5 ms more, each |
| boot as `run.sh` runs it: share, disk and entropy | 42.5 ms |
| the kernel's `crng init done` with the entropy device | at 34 ms, before init |
| the same without the entropy device | 21 s into `apps/hello`'s run |

The kernel options cost nothing measurable: the base boot is M1's. Each
virtio-pci device the framework attaches costs about 8.5 ms of probing
before init runs, measured twice each over seven combinations of share,
disk and entropy, the last with a runner variant built in the scratchpad
without the entropy device (not committed). Two M1-era logs show a boot
with the share at 17.7 ms, so the cost is not always paid; today it was,
every time, within 0.2 ms. The entropy device stays: without it the
kernel's generator seeds itself from interrupt timing 21 s into a run, so
`getrandom` for a space id would block that long. The way to remove the
device, if 8.5 ms of boot ever matters, is a per-store secret in the
superblock and a counter (docs/m2.md 8).
