# 2026-12-11, typed Mailbox polling and bounded prefetch

A typed nonblocking select takes at most one queued message. A bulk
prefetch takes up to 16. Both operations serve older receive requests
first and leave no credit for future sends. The bulk gateway still
batches its receives and writes. This changes when its receive batch
can fill.

The [M5 Max Mac](README.md#november-2026-mac-setups) ran macOS 27.2
with 16 KiB pages. Garden ran Linux 7.3.3 with 4 KiB pages, four vCPUs
and 2,048 MiB RAM. All boots used EL0 cells, nesting disabled and an
incognito store.

## Agent port

The [gateway port workload](gateway-g-port.md#matched-boots) sent 64
one-MiB records per inbound pass or 64 PIXELS records per outbound pass.
Each entry is median MB/s (range) across six passes in two boots. The
inbound boot order was C, previous G, updated G, updated G, previous G,
C. Outbound exchanged C and updated G. The previous G gateway used
its matching image at `3ef6bda1`. C and updated G used the updated
supervisor. The runner, kernel and workload were common to all variants.

| Direction | C | Previous G | Updated G |
|---|---:|---:|---:|
| Inbound | 1,460.2 (1,435.7–1,488.2) | 921.7 (710.3–1,221.4) | 793.7 (598.6–911.5) |
| Outbound | 929.6 (575.8–1,147.2) | 2,130.9 (1,829.0–2,446.6) | 1,717.2 (977.4–2,368.7) |

A separate outbound pass paused the reader for 500 ms, compared all
1,044,480 PIXELS payload bytes, then received PONG on the same connection.

The updated G median was 14% below previous G inbound and 19% below it
outbound in this window. Previous G could post credits for future
arrivals. The figures include the runtime and supervisor changes together.
A separate inbound sweep tested dispatching the posted messages inside
prefetch. C, previous G, updated G and the dispatch variant measured
1,344, 1,412, 905 and 939 MB/s respectively (six passes each). Immediate
dispatch did not recover the difference.

An earlier sweep overlapped the web and SDK builds. C, previous G and
updated G measured 144, 182 and 78 MB/s inbound and 317, 941 and
707 MB/s outbound (six passes per direction). The table above uses the
repeat after the native builds finished.

## Hello

| Supervisor | Synchronous NOP, ns/op | Batched NOP, ns/op |
|---|---:|---:|
| Before | 1140, 1146 | 5, 6 |
| After | 1117, 1102 | 5, 5 |

Each boot ran one million synchronous NOPs and one million batched NOPs.
The boot order was before, after, after, before.
During the builds, the same sequence measured 2,780–3,505 ns synchronous
and 13–14 ns batched before, and 3,075–3,239 ns and 10–16 ns after.
