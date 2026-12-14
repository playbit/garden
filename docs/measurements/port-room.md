# 2026-12-13, byte-stream Channel waits, hello and agent port

On the [M5 Max Mac](README.md#november-2026-mac-setups), macOS 27.2
with 16 KiB pages, Linux 7.3.3 with 4 KiB pages, 2,048 MiB and four
vCPUs per incognito VM, EL0 cells, nesting off. The shared machine
also ran other builds.

Compare `27722c44` (A) with the same tree plus port ROOM and the G
gateway retry at `661dadd2` (B). Switch the initramfs and gateway together. Run
A B B A A B for hello, one boot each time, one million synchronous
NOPs then one million batched 1,000 per doorbell. For each of the
first four runs, use two further boots and three passes per workload
per boot. As in [shared Mailbox reads](mailbox-shared-reads.md#agent-port),
use 1 MiB socket buffers and decimal MB/s.

- Gateway alone, 64 unknown records of 1,048,576 payload bytes per
  pass validated by ERROR, then 1,000 PING/PONG round trips per pass.
- Compositor, gateway, GPU and inputbench, 64 reads of 1,044,480
  bytes of rows from a captured frame per pass. Each direction
  counts its eight-byte record headers. Capture is outside the timer.

Medians (minimum–maximum), three boots for hello and six passes for
each port result. The paired series completed. Initial build checks
and exploratory runs are outside it.

| Workload | A | B |
|---|---:|---:|
| Hello synchronous, ns per trip | 1,191 (1,188–1,296) | 1,209 (1,142–1,288) |
| Hello batched, ns per op | 6 (6–7) | 6 (5–6) |
| In, MB/s | 553.75 (478.7–628) | 603.2 (576.1–715.8) |
| Out, MB/s | 2,342.1 (1,972.7–2,537.6) | 1,469.65 (1,363–1,529.1) |
| PING, µs per trip | 108.5 (78.8–137.8) | 142.4 (130.7–155.2) |

Hello never sends to a port. These bulk passes exercise the usual
batched path. They do not measure a stalled reader. The first series
showed lower outbound throughput and longer PING times with B.

## Checking the outbound result

Repeat with the compositor present for both outbound and PING, in
order B A A B A B B A. Each boot gives five passes of 128 records
each and three passes of 1,000 PINGs. An initial connection closed
before its first PING. Restart the series with two seconds for startup.
Across 20 outbound passes and 12 PING passes per build:

| Workload | A | B |
|---|---:|---:|
| Out, MB/s | 1,171.8 (635.2–1,779) | 915.15 (234.6–1,665.1) |
| PING, µs per trip | 240.05 (135.2–825.5) | 276.4 (102.4–745) |

Also cross the gateway and image in the original three-pass workloads,
old gateway first and last. The old gateway on B delivered
1,236.85 (350.7–1,446.3) MB/s out and the new gateway on A
1,484.65 (371–1,757.6) MB/s, six passes each. Host load changed
considerably between boots.

The repeat also has lower median outbound throughput and higher PING
latency with B. B won two of the four adjacent outbound boot pairs
by median. Treat the slowdown as a risk. These runs do not isolate
a cost to the gateway or the supervisor.

## Shared-handle cancellation

After adjusting retries on a canceled G send and waking selects behind
a blocked ordinary send, repeat the first series in reverse order,
new, A, A, new, new, A. Again three hello boots each and six passes
per port workload, all completed. The port passes are unchanged.
These are the numbers for the final version.

| Workload | A | Final |
|---|---:|---:|
| Hello synchronous, ns per trip | 1,453 (1,352–1,601) | 1,393 (1,359–1,575) |
| Hello batched, ns per op | 7 (7–53) | 8 (7–8) |
| In, MB/s | 437.75 (264.9–695.6) | 709.75 (591–958.7) |
| Out, MB/s | 1,946.6 (1,494–2,084.5) | 884.85 (458.6–913) |
| PING, µs per trip | 77.95 (66.2–142.7) | 73.45 (71.5–79.2) |

## Batching check

To reduce the interval between samples, keep both VMs up and alternate
individual passes in pairs, reversing the order each pair. Use the
same compositor, GPU, init and inputbench binaries in both. Compare
the saved images and gateway binaries from A and `94e293e2`. After
32 warm-up requests, each VM runs twelve passes of 128 reads of
1,044,480 bytes, each followed by 500 PINGs. Repeat with the VMs
started in the opposite order. The first setup attempt omitted the
host GPU port and ended before sampling. Other builds were running.

| Boot order | A out, MB/s | Patched out, MB/s | A PING, µs | Patched PING, µs |
|---|---:|---:|---:|---:|
| A first | 880.9 (339.8–1,566.1) | 784.5 (621.3–1,365.3) | 371.25 (107.1–605.3) | 300.75 (186.3–565.6) |
| Patched first | 536.95 (330.8–1,197) | 765.75 (154.6–1,214.7) | 339.25 (203.4–572.3) | 353.2 (210.4–953.6) |

The gateway's exit count from CELLS around the bulk transfer rose by
exactly 2,700 on all 48 passes. This includes the inspection overhead.
Batching is intact. The patched gateway had higher throughput in 14
of 24 pairs. The lower outbound medians in the separate boots remain
a concern, with no consistent size of the effect on the shared Mac.
