# 2026-12-11, the G gateway's bulk agent port

A 1 MiB record crosses the cell boundary in messages of at most 4,000
bytes. The initial G gateway issued one receive credit per turn of its
event loop. Its reply path copied each slice into a variable-size
channel value and suspended on a typed send. The C gateway issued up
to 16 credits for the remaining body and sent bytes from cell RAM.

The G gateway now asks for up to 16 messages once the length is known.
It divides the remaining bytes by 4,000 and rounds down, so the record
cannot finish before the last requested message. The receiver reserves
space before issuing the batch. Programs that use prefetch get a separate
64 KiB pool so a full batch leaves room for unrelated channel replies. A
stalled operator leaves Home and the boot channel in the gateway's select.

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
| C | 1,421.9 (1,305.1–1,536.5) | 1,183.2 (732.4–1,259.9) |
| G before the fix | 344.0 (316.4–364.9) | 281.9 (250.3–322.6) |
| G after the fix | 1,439.0 (1,252.1–1,502.0) | 1,882.6 (996.8–2,581.1) |

The updated binary came from the signed build at `c3203a39`. The inbound
and outbound sweeps started at 4:34 and 4:35 PM PT, with one-minute Mac
load averages of 57 and 40, respectively.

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
[the earlier port benchmark](port-pulls.md). On the final image, median throughput rose
4.2× inbound and 6.7× outbound over the initial G port. Relative to the
matched C runs, G was 1.2% faster inbound and 59.1% faster outbound.
Outbound varied substantially between boots and measurement windows.

An earlier pair of counterbalanced sweeps used the same procedure, before
the bulk reader gained its own stash. The inbound sweep ran around
4:10 PM PT with a one-minute Mac load average of 34–36. The outbound
sweep ran at 4:21 PM after adding batched writes. Those C / initial G /
updated G medians were 814.6 / 225.3 / 888.7 MB/s inbound and
903.6 / 234.9 / 853.0 MB/s outbound. Updated G was 5.6% below C
outbound in that window. The two windows do not isolate the performance
effect of the storage change.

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
1,770 ns and 7 ns on the initial update, 1,542 ns and 8 ns on the
batched writer, and 1,157 ns and 6 ns on the signed image at `c3203a39`.
The later mailbox grant and reader-lifetime checks repeated hello on the
same VM configuration. It measured 1,187 ns synchronous and 6 ns batched
before the fixes, and 1,144 ns and 5 ns afterward. Each boot ran a
million NOPs per case. A further pair of boots checked the new counted
receive flag: 1,253 ns synchronous and 7 ns batched before the flag,
and 1,186 ns and 6 ns with it. Hello exercises the supervisor
independently of the gateway and had one sample per image.
