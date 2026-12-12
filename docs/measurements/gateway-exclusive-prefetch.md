# 2026-12-11, G gateway throughput with exclusive-port prefetch

The gateway reserves up to 16 future reads while it holds the only
receive capability for the operator device port. Init moves the port to
the gateway with SEND and RECV. The supervisor checks that the handle
cannot be delegated, the endpoint has one receiver including grants
in transit, and there is no earlier credit. Other readers take queued
messages in bounded batches. This keeps a duplicate handle's poll or
prefetch from interfering with a parked reader.

The [M5 Max Mac](README.md#november-2026-mac-setups) ran macOS 27.2 with
16 KiB host pages. The four-vCPU, 2,048 MiB VM ran Linux 7.3.3 with 4 KiB
pages, EL0 cells, nesting disabled and an incognito store.

## Agent port

The [portbench workload](gateway-g-port.md#matched-boots) sent 64
one-MiB records per inbound pass and returned 64 PIXELS records of
1,044,480 payload bytes per outbound pass. Each entry gives median
decimal MB/s and the range over 12 passes in four VM boots. Each
direction used two counterbalanced sweeps. Inbound began C, historical
G, bounded G, exclusive G, then reversed that order. The second sweep
started in reverse order and finished in forward order. Outbound exchanged
the forward and reverse sequences.

| Gateway | Inbound MB/s | Outbound MB/s |
|---|---:|---:|
| C | 1,409.5 (1,258.0–1,579.1) | 1,200.2 (700.1–1,269.2) |
| G at `3ef6bda1` | 1,359.0 (1,241.3–1,483.6) | 1,701.8 (1,123.2–2,583.5) |
| G, bounded prefetch | 955.4 (830.2–1,038.2) | 1,482.7 (1,143.4–2,728.4) |
| G, exclusive-port prefetch | 1,314.8 (1,205.1–1,502.7) | 1,906.6 (1,134.2–2,781.8) |

The bounded and exclusive runs used identical G gateway and init
binaries from `52f6fbf7`, which includes main at `b759f212`. Their images
differed only in the supervisor mailbox object. The bounded supervisor
reported ordinary counted delivery at import. The final supervisor
certified the exclusive port and G posted future reads. Two separate
instrumented boots, one per image, confirmed which path the gateway used.
The timed runs used the uninstrumented gateway. C ran on the final
image. Historical G used its matching supervisor and init at the earlier
API revision. All four ran on the same Mac runner and guest kernel.

Exclusive prefetch improved the inbound median by 37.6% over bounded
prefetch. Each boot transferred 201,328,152 bytes into the agent port
over three passes. The supervisor paused input when the endpoint queue
filled. Bounded prefetch produced 5,762–5,769 pauses per boot. Exclusive
prefetch reduced that to 3,155–3,277, close to C’s 3,140–3,242 and the
historical G gateway’s 3,150–3,285.

The exclusive G inbound median was 3.3% below historical G and 6.7%
below C. A separate six-pass inbound comparison alternated exclusive G,
historical G, historical G, exclusive G. Its medians were 1,381.9 MB/s
(range 784.4–1,488.7) for exclusive G and 1,459.8 MB/s (1,371.5–1,498.6)
for historical G. These figures are separate from the table. The historical
comparison includes the compiler and supervisor changes between the two
revisions. The ranges overlap, and the pause counts do not isolate a cause
for the remaining median difference.

A separate run paused the reader for 500 ms, compared all 1,044,480 PIXELS
bytes with a reference capture, and received PONG on the same connection.

## Hello

Each boot of `tests/hello` ran one million synchronous NOPs and one
million batched NOPs. The order was bounded, exclusive, exclusive, bounded.

| Supervisor | Synchronous ns/op | Batched ns/op |
|---|---:|---:|
| Bounded | 1118, 1118 | 5, 5 |
| Exclusive | 1167, 1128 | 5, 5 |
