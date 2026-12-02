# 2026-12-02, G2, init starts and one-app builds

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), macOS 27.2
build 26B123, 16 KiB Mac pages, Linux 7.3.3 with 4 KiB pages, four vCPUs,
2 GiB RAM and EL0 cells without nesting. The named instance used a disposable
512 MiB disk and persistent profile key. Development SDK, base `ae11a82`, measured change `223e6c9`.

## Starting a code hash

One sample per row. The CLI timed START through init's reply. The harness
then waited for exit zero and checked the output. VM boot, graph import,
compiler snapshot preparation and cell execution are outside these times.

| Request | Elapsed |
|---|---:|
| Hello, cold build and start | 3,425.941 ms |
| Hello, same instance | 0.654 ms |
| Hello, authenticated fill after reboot | 1.535 ms |
| Small program, first revision | 614.192 ms |
| Small program, new code hash after edit | 615.662 ms |
| Hello, rebuild after rejecting and deleting damaged executable | 2,353.201 ms |

A compiler-disabled collection refused before sweeping. The next trusted boot
started the pinned Hello in 1.877 ms and retained the parent's checked child.

The persistent-hit boot transferred 120 bytes from the host and one
acknowledgement byte from init over the build port. There was no BUILD record.

## Build paths

One warm-up and five measured pairs per program, source build then direct
one-app SDK build. Times are command launch to exit on the host, median
with observed range in parentheses. The entire flat binary compared equal
in each pair. C byte counts are from the checked canonical mirror, using
the same compiler and named root as the port.

| Program | C to host (bytes) | Flat binary to cell (bytes) | Source build (ms) | Local SDK build (ms) |
|---|---:|---:|---:|---:|
| Hello | 106,236 | 47,284 | 492.27 (491.66–494.42) | 299.71 (297.43–301.48) |
| Clicker | 223,365 | 76,196 | 592.47 (590.27–593.65) | 397.87 (396.09–399.67) |

GBD1 adds a 16-byte request header and 48 bytes of reply header and digest.
The explicit source-build command also returns the flat bytes to the CLI.
An init-driven build consumes the result inside the guest. The direct SDK
command reads local source and transfers zero bytes across the VM boundary.

The ref-qualified SDK command also built each program once. It exported
1,667,260 bytes of source and C digest files across 370 files per command,
excluding protocol framing. Hello took 529 ms and Clicker took 628 ms as
reported by the SDK command, including export. Their binaries matched the
port outputs. A subsequent push would transfer the flat binary back to init.

Run `python3 tests/build-cache.py --measure` after `gmake`.

## Guest Hello

One incognito boot each of `./run.sh incognito=1 _build/tests/hello.bin`
on the base and revised head, with the acceptance VM stopped. The million
synchronous NOPs averaged 27,942 ns before and 38,428 ns after. The
million batched NOPs averaged 55 ns and 45 ns. Both cells exited zero.
These single-boot samples do not isolate the effect of the change.
