# 2026-12-11, the G gateway's bulk agent port

A 1 MiB record crosses the cell boundary in messages of at most 4,000
bytes. The initial G gateway issued one receive credit per turn of its
event loop. Its reply path copied each slice into a variable-size
channel value and suspended on a typed send. The C gateway issued up
to 16 credits for the remaining body and sent bytes from cell RAM.

The G gateway now asks for up to 16 messages once the length is known.
It divides the remaining bytes by 4,000 and rounds down, so the record
cannot finish before the last requested message. The receiver reserves
space before issuing the batch. A stalled operator leaves Home and the
boot channel in the gateway's select.

For a long reply, the gateway sends the header and first payload slice
in one message. It then submits up to 16 full 4,000-byte messages per
doorbell, checking the result of every send. A short tail goes separately
after all earlier pieces succeeded. The device accepts zero or all the
bytes of a message. Submitting equal-size pieces together means a full
ring that refuses one piece also refuses the rest of that batch. A
refusal still faults the gateway, as a failed single send did. Slices
in cell RAM can go straight to the supervisor.

## Matched boots

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), macOS
27.2 with 16 KiB host pages, Linux 7.3.3 with 4 KiB pages, 2,048 MiB,
four vCPUs, EL0 cells, nesting disabled, incognito disk. The same signed
runner, kernel, initramfs, init and benchmark programs booted each gateway.
The C binary and original G binary were the PR review fixtures for
`d2971958`. Only the gateway binary varied within each direction.

| Gateway | Inbound MB/s, median (range) | Outbound MB/s, median (range) |
|---|---:|---:|
| C | 814.6 (357.2–1,121.4) | 903.6 (572.5–947.2) |
| G before the fix | 225.3 (146.8–314.2) | 234.9 (137.6–296.9) |
| G after the fix | 888.7 (740.9–1,006.2) | 853.0 (653.7–1,796.5) |

The inbound sweep ran around 4:10 PM PT with a one-minute Mac load
average of 34–36. The gateway subsequently gained batched writes. Its
bulk receive path stayed the same. The outbound sweep at 4:21 PM PT
compared that final writer with both reference binaries. At 4:25 PM,
one further boot with the gateway binary from the final signed build
repeated the inbound check at 1,068.4, 1,058.9 and 772.2 MB/s. The table
uses only the counterbalanced sweeps.

Each result covers 12 passes across four boots per gateway and direction.
For each direction the first sequence was C, original G, updated G,
updated G, original G, C. The second exchanged the C and updated G
positions. All passes are included. Each used the default 1 MiB socket
buffers in `tests/portbench.py`:

- **Inbound.** `in 1048576 64 3` on an instance with just init and the
  gateway. Per pass the client sent 64 records of 1,048,576 payload bytes
  plus an 8-byte header each, checking the error for each unknown type.
- **Outbound.** `out 64 3` on an instance also running the compositor,
  GPU relay and `tests/inputbench`. The client took a screenshot, then
  read 64 PIXELS records of 1,044,480 payload bytes plus an 8-byte
  header each, checking each size and its following DONE. A separate
  run paused the reader for 500 ms, verified the 1,044,480 payload
  bytes against a reference capture and received PONG on the same stream.

Throughput counts decimal MB of wire records as in
[the earlier port benchmark](port-pulls.md). Across these boots, median
time per 4,000 bytes fell from 17.8 to 4.5 µs inbound and from 17.0 to
4.7 µs outbound. The updated G median was 9.1% above the matched C
median inbound and 5.6% below it outbound. The ranges overlap in both
directions.

## Outbound diagnosis

Before batching, the G gateway sent each byte slice with a separate
doorbell. In the earlier 4:10 PM outbound sweep, the C, initial G and
direct-slice G medians were 943, 264 and 774 MB/s, respectively. A
separate diagnostic alternated four writers within one VM. Each ran eight
passes of the same 64-record screenshot test. Medians were 440 MB/s for
the G direct-slice writer, 327 MB/s for a hand-written C direct writer,
381 MB/s for C with a 64 KiB staging buffer and 623 MB/s for the
16-message batched writer. Throughput varied over the run. Grouping the
supervisor sends reduced the doorbells per bulk reply and gave the highest
median in the within-VM comparison.

## Hello

On separate boots, the existing `tests/hello` measured 1,594 ns per
synchronous NOP and 11 ns per batched NOP before these changes,
1,770 ns and 7 ns on the intermediate image, and 1,542 ns and 8 ns on
the final signed image. Each boot ran a million NOPs
per case. Hello exercises the supervisor independently of the gateway
and had one sample per image.
