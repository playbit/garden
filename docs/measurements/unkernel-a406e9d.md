# 2026-12-05, the web host on unkernel a406e9d: hello, compute and Home in a browser tab on the kernel before and after

The web host's kernel and CPU emulator are unkernel's (docs/web.md),
built at a pinned commit with Garden's shmem hook and
`host/web/esr.patch` (host/web/setup.sh, host/web/build.sh). The pin
moved from df6d726 (v0.2.0-261128) to a406e9d, unkernel's main on
2026-12-05, 79 commits on and past its release v0.3.0-261202-b033dc7.
The kernel's patch series is the same at b033dc7 and a406e9d; what
follows the release is emulator and SDK work.

What moved under `sv` and the cells:

- **The emulator.** Nine commits to kwemu and its aarch64 JIT, one of
  them a fuzz test: a rework that chains compiled modules, marks code
  exactly and fuses multiply-add (unkernel #135); data TLBs grown to
  16,384 entries; LD2-4 and ST2-4, UMULH and SMULH, the scalar SIMD
  conversions, and floating-point reductions and vector arithmetic
  translated inline; same-page regions kept when chaining (unkernel
  #193); chaining turned on in desktop Safari.
- **The kernel.** Its one-CPU configuration, the one Garden builds
  (`KW_SMP=0`), gained drivers for the browser's Bluetooth, camera,
  serial ports and USB, with USB serial adapters, and squashfs, erofs's
  LZMA, FAT and exFAT, and ISO 9660 with the code pages they read. The
  Kubernetes and BPF options went into the SMP configuration only.
  `vmlinux32.wasm` is 8,772,670 bytes at df6d726 and 9,028,626
  at a406e9d, 256 KB more; 2,904,794 and 3,006,300 through `gzip -9`,
  101 KB more. Garden's hook and `esr.patch` apply to it unchanged.
- **The SDK** the page loads: `web.js` and the chunks it imports at
  once are 865,770 bytes at df6d726 and 1,251,252 at a406e9d; 238,377 and
  337,084 through `gzip -9`. A further 206 KB chunk is imported only on
  demand, and the page does not ask for it.

unkernel's own initramfs now turns address-space randomisation off at
boot (7fc2d4e). Garden boots its own initramfs, with `sv` as `/init`,
so the guest keeps Linux's default, on, under both pins.

## Method

[M5 Max host](README.md#november-2026-mac-setups). The headless shell
of Chromium 149 (149.0.7827.55), the kernel and the cells on one thread
of the tab, one CPU, 2,048 MiB, a new browser for every run. Garden is
main at 8dda31c9 for both arms: `sv`, the launcher, the cells built for
the web target, and the page. Only the kernel and the SDK differ, each
built by `host/web/build.sh` in the same VM with the same compiler; the
df6d726 kernel built again has the bytes of that VM's build of
2026-11-29, and the size of the one
[unkernel-df6d726.md](unkernel-df6d726.md) measured. Two servers gave
the one page each its kernel and SDK. One sitting, 16 pairs of each
workload, the order of each pair by a coin. After each of the 160
runs, the Mac's one-minute load average read 1.3 to 3.0, its
five-minute one 2.1 to 3.7.

The guest's counter in a tab counts instructions and not time
(docs/measurements/web-host.md), so no figure here is one a cell prints
from its counter. `hello`'s are those it prints from `sv`'s two `CLOCK`
calls, the browser host's clock. The others are the page's own
timestamps on the console's lines, in milliseconds since the page
began:

- `tests.pingpong`: from `sv`'s line that starts the cell to the cell's
  line with its million round trips between two coroutines.
- `tests/membench`: from the cell's start to its line that the checks
  of every length and alignment passed (14,448 memsets, 77,056 memcpys,
  775,376 memmoves, each byte compared), and from that line to the
  cell's exit, the timed passes at four sizes.
- `tests/kvbench`: from the cell's start to its exit, the whole run:
  10,000 small entries, 100 MiB of values, the commits, a compaction
  and a verify on the page's store in memory.
- Home: the cells of Home, the gateway, the source cell, the GPU cell,
  the clipboard and the filesystem at 1280 by 800, to Home's line that
  it is on screen.

## What it read

Medians of 16 runs, ranges in brackets, and after less before by pair:

| Workload | df6d726 | a406e9d | By pair |
|---|---|---|---|
| `hello`, a synchronous round trip, µs | 9.03 (8.73 to 9.44) | 7.91 (7.61 to 8.13) | -1.09, 16 of 16 below zero |
| `hello`, a batched op, ns | 118 (116 to 124) | 90.5 (88 to 94) | -27, 16 below |
| `tests.pingpong`, 1,000,000 round trips, ms | 472 (464 to 487) | 399 (396 to 407) | -69.5, 16 below |
| `tests/membench`, the checks, ms | 1,250 (1,244 to 1,254) | 1,213 (1,146 to 1,227) | -38, 16 below |
| `tests/membench`, the timed passes, ms | 466 (464 to 469) | 466 (464 to 467) | -1, 10 below, 5 at zero, 1 above |
| `tests/kvbench`, the whole run, ms | 1,596 (1,539 to 1,626) | 1,470 (1,430 to 1,479) | -126.5, 16 below |
| Home on screen, since its cell started, ms | 153 (146 to 160) | 147 (140 to 154) | -6, 14 below, 2 above |
| Home on screen, since the page began, ms | 332 (325 to 339) | 326 (319 to 333) | -6, 14 below, 2 above |
| `sv`'s first line, since the page began, ms | 94 (90 to 100) | 95 (87 to 100) | 0, 27 below, 27 above, 10 at zero |

The last row pools the 64 pairs of `hello`, `tests.pingpong`,
`tests/membench` and `tests/kvbench`.

## What to take from it

Emulated user code runs faster on a406e9d, every pair of every compute
workload one way: a batched op is 23% quicker, the coroutine ping-pong
15%, the store's benchmark 8%, the byte checks 3%. A synchronous round
trip, a system call into the kernel and back, is 12% quicker. The
emulator's commits are the likely cause; which of them was not
isolated, nor whether the 12% is the emulator's code around the call
or the kernel's.

The runtime's `memset` and `memcpy` at sizes from 64 bytes to 4.6 MiB,
the timed passes, read the same, though the emulator's data TLBs grew
from 1,024 entries to 16,384 (8db69bc) and the 4.6 MiB copy touches
some 2,350 pages, past the old reach and within the new. What bounds
these loops (cell/mem.c) was not looked for.

The larger kernel and SDK cost the page nothing that its first `sv`
line shows: the pairs split both ways. Home is on screen 6 ms sooner,
and the 6 ms are all after its cell started, where the six cells' own
start-up code runs.

The df6d726 arm reads 9.03 µs and 118 ns where
[unkernel-df6d726.md](unkernel-df6d726.md) read 9.78 µs and 122.5 ns
for the same kernel. That sitting's Mac had a load average of 8 to 17,
this one's under 4, and that sitting's Garden was the legacy
repository's aa532ad9, this one's 8dda31c9.

## Not measured

The GPU ring's round trip by a clock that is time: `tests/gpuring` and
`tests/wgputest` pass on both kernels, the triangle's SHA-256 the same,
and their figures in the tab are by the instruction counter. The source
cell's whole read of a tree in the tab, which needs a seeded store
(source-kept-tree.md, "Browser tab"). v0.3.0-261202-b033dc7 alone, to
tell the release's emulator from the emulator commits after it (the
data TLBs, LD2-4 and ST2-4, UMULH and SMULH, the conversions, unkernel
#193). A visible browser window, Safari and Firefox.
