# M13 · Five local instances, 2026-12-15

[Discovery](../../ap/guest.md#instance-discovery) on one Apple
M5 Max, 16 KiB host pages, macOS 27.2, Garden Linux 7.3.3 in VZ, EL0 cells
without nested virtualization. Garden bases `cd805b43` and `f47a7a9c` (docs only between them),
garden-ap fixtures `5ece083` and `3dc0126`, private IPv4 relay on the same Mac. Two offscreen Homes and
three headless guests, separate disks and NICs. No hosted machines.
The gateway provisioned test accounts. Discovery runs in the AP cell
and never queries the gateway.

## Cost of filling the room

The fixture's client topic capture for five successive admissions had
five Joins and fourteen Sends, **1,487 bytes** including frame prefixes.
No further client topic frame arrived during five quiet seconds. This
excludes control, handshakes, QUIC packets and transport keepalives.
The provider's waiting read can still wake every 200 ms.

| Topic frames | Count | Bytes including prefixes |
| --- | ---: | ---: |
| Join | 5 | 185 |
| Send with sealed ID | 14 | 1,302 |
| Joined | 5 | 595 |
| Presence | 10 | 700 |
| Message | 20 | 2,180 |
| Accepted | 14 | 182 |

The last four rows are calculated from [frame sizes](../../ap/protocol.md),
not packet measurements. Each arrival after the first broadcasts once.
Each already present peer answers once by unicast. A join costs linear
traffic in current membership. Filling the room costs quadratic traffic.
The AP limit of 32 counts streams, including any overlapping memberships.
We tested five. A local view holds up to 512 ID bytes and the stream
worker keeps 496 bytes of ID bindings beside the existing peer table.

## Four or five streams

[Run the five guests](../../tools/sharing/test-instances.py) with two
replicators and one PUT waiting at offset zero. Fetch ten Source objects
(776 bytes) and check the two disks have identical roots and both random
rows. Sample `garden cells` and `ps -o rss=` before releasing the PUT.
Count distinct connection IDs in the relay route log and compare the
discovery capture before and after the work.

| While PUT is held | Four, yield discovery | Five, stay joined |
| --- | ---: | ---: |
| AP connections for five VMs | 5 | 5 |
| Home rows, publisher / reader | 4 / 1 offline | 5 / 5 |
| Discovery frames from clients through sample | 24 | 19 |
| QUIC provider BSS, bytes | 3,925,696 | 3,999,904 |
| Provider held MiB, publisher / reader | 6.0 / 6.0 | 6.0 / 6.2 |
| AP cell held MiB, publisher / reader with test uploader | 5.8 / 6.1 | 5.8 / 6.1 |
| Relay process RSS, KiB in paired run | 21,776 | 21,984 |

For the four-stream comparison, run the yielding worker and link from
local prototype `654131ff` on the first base, use the original provider
and relay, and stop at the screenshot before the stable-view assertion.
In the paired runs both owners resumed after Add installed the root.
The final harness resumes the owners during Add. It saw 20,112 KiB
relay RSS with five streams. These are noisy whole-process snapshots,
including the Go test harness. Their spread exceeds the paired difference.
The server permits another 41 bytes before Finished. Its connection
receive window and the guest's 65,536-byte window are unchanged.

`llvm-size` on the provider ELF and `llvm-nm -S` on `gv_states` both
give **74,208 additional bytes** reserved across four connection slots.
Each adds 18,552 bytes including 8 KiB in each direction, a receive bitmap
and ACK bookkeeping. This also applies to providers with no AP traffic.
The other four stream slots per connection remain available to the peer.
The dispatcher still issues at most twelve endpoints in total.

Clang `-fstack-usage` on the generated provider C with the app flags
showed a redundant 167,168-byte frame for stream initialization during
dial. The new transport already cleared that storage. Setting only the
limits removes the nested frame. The main coroutine and start frames
were 176,400 and 690,384 bytes in both five-slot builds. These are static
frame sizes, independent of BSS and process RSS.

Stream 0 renews admission. A Source publisher serves future fetches,
a store waits for edits and an upload may wait for data. Source already
handles a cache hit locally. Removing the separate restore admission
request saved a task but freed no stream. With discovery held open on
four, the earlier store test timed out fetching Source after 60 seconds.
Yielding lets Add proceed by reporting a false departure. Five slots
keep the original work and the membership on one connection. Further
concurrent users still compete for credit.

## Observations

Wall time includes CLI calls and polling on a shared Mac. The second
run substituted the replication branch's `src/sys/ap/store.g` (Git blob
`c9a75093`) in a scratch build. Both kept the same five rows through
the transfer, upload reset and five more quiet seconds.

| Action to observed result | Main store | Store wakeup |
| --- | ---: | ---: |
| Fixture disconnect to both Homes local only, offline | 141 ms | 146 ms |
| Release handshake gate to same five IDs with fresh peers | 980 ms | 982 ms |
| Halt selected headless guest to four rows | 44,927 ms | 44,896 ms |
| Sign out in Home to four remaining rows | 271 ms | 274 ms |

A silent halt leaves a stale row until the relay notices. A fast reboot
can show both boots briefly. Reopening the same disk by name produced
a different ID and cleared the selection. Switching accounts split the
group four plus one. Returning restored the five IDs. The [guest test](../../src/tests/instances.g)
also reorders rows, overlaps two routes and visits history after
replacement by a different boot with the same displayed prefix.
