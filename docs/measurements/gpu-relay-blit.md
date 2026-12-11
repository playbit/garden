# 2026-12-11, GPU relay payload copy time and throughput

The [G port](gpu-relay-g.md) lost throughput on both 16 MiB transfers in
`tests.wgpubench` (M7 acceptance 5). These runs used the same Apple M5 Max
(Mac17,7), macOS 27.2 with 16 KiB pages, and Garden Linux 7.3.3 with 4 KiB
pages, four vCPUs, 2 GiB and EL0 cells without nesting. Each boot used an
incognito disk, the memory display and Dawn chromium/7895 on Metal.

## Where the relay spends time

On a write, the relay copies a frame from the client queue into private
storage, then from there onto the host ring. A readback takes the reverse
path. Temporary counters around the relay's queue reads and puts totaled
guest counter ticks and payload bytes for successful operations of 64 KiB or
more. Each direction carried 48 one-MiB frames per boot. The client queue
can also be read again while the host ring is full. Those bytes count each
time. The table gives the median and range of three boot means, in µs/MiB.

| Queue operation | C | G before | G after |
|---|---:|---:|---:|
| Write, client queue to private buffer | 24.0 (22.2–25.0) | 73.4 (73.1–81.6) | 25.0 (24.1–25.0) |
| Write, private buffer to host ring | 19.8 (19.8–20.2) | 66.7 (65.2–67.6) | 20.4 (20.2–20.9) |
| Readback, host ring to private buffer | 24.8 (24.1–26.5) | 75.0 (71.2–76.7) | 27.0 (24.3–27.1) |
| Readback, private buffer to client queue | 26.2 (25.6–29.1) | 81.9 (78.5–85.0) | 27.0 (26.3–28.7) |

The old G `std.wgpu.blit` decoded and stored a record for each 4 KiB.
In the relay binary, each page cleared a temporary, passed through three
page copies, and issued a `dmb ish` barrier. C used a direct copy for each
contiguous part of the frame. The new G loop slices both ranges once and
copies bytes directly. The compiled bulk loop loads and stores 32 bytes per
iteration. The relay still validates each frame header and publishes the
new queue position after copying the payload.

## End-to-end benchmark

All timings below used uninstrumented binaries. C is the relay from before
the port, O is the G relay at `9e8fb163`, and N is the new G relay. All
three ran the same saved benchmark executable from `9e8fb163`. The client
also calls `std.wgpu.blit`, so a fourth configuration (S) ran the rebuilt
client with the new relay. Boot order was C/O/N/S, S/N/O/C, C/N/O/S.

| Measurement, median (range) | C | G before | G after | G after, rebuilt client |
|---|---:|---:|---:|---:|
| 16 MiB write, MiB/s | 3,375 (1,481–4,366) | 1,976 (1,261–4,105) | 3,300 (1,660–4,859) | 4,687 (1,198–5,683) |
| 16 MiB mapped readback, MiB/s | 4,703 (2,288–5,999) | 3,382 (1,235–3,999) | 5,475 (2,444–6,073) | 7,772 (3,277–9,871) |
| Empty submit to work done, back to back, µs | 32.1 (31.2–57.6) | 42.9 (39.1–135.2) | 39.5 (33.1–43.0) | 41.3 (38.2–53.1) |
| Same round trip, 200 µs between submits, µs | 77.1 (74.2–106.8) | 89.2 (75.4–134.9) | 79.8 (61.9–84.3) | 74.5 (64.8–90.8) |
| Frame on host ring to next reply for stream, µs | 48.8 (48.5–70.2) | 56.7 (53.0–121.5) | 53.1 (41.3–55.0) | 52.1 (49.2–57.2) |

Each transfer row includes all nine transfers per configuration, including
first use. Every byte of every readback matched. The submit rows summarize
three boot means of 1,000 round trips each. The last row summarizes three
per-boot means reported by the relay. The throughput ranges overlap across
boots on this shared Mac. The per-operation profile above isolates the
change in copy cost. The idle spin remains 50 µs.

## tests/hello

One boot before the change and one after ran a million synchronous and a
million batched NOPs each. A synchronous round trip took 1,514 ns before
and 1,114 ns after. A batched NOP took 12 ns before and 5 ns after. Hello
runs alone and does not exercise the GPU copy.
