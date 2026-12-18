# 2026-12-18, K4 admission relief on a quiet link

[Raw progress](../kvr.md#progress-without-cell-exits) ·
[Storage admission experiment](storage-admission.md) ·
[Grant relief](kvr-grant-relief.md)

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Garden Linux
7.3.3 with 4 KiB pages, four vCPUs and 2 GiB per guest. EL0 cells,
no nesting. Other builds shared the machine throughout. The control
uses `d432b8bfe` with the new pressure stimulus and worker probe.

## Recovery

[Two guests](../../tests/kvr.py) each held a live writer on a private
Space on a disposable 256 MiB disk. Each device refused another block.
One peer pulled directly and one used a boot owner's APPLY. The harness
paused the pressure cells, established the link, waited for both OVERs
and observed a full second without traffic after 400 ms to settle.

The follower's pressure cell resumed first. It discarded its prepared
blocks and kept its writer open. Only after the link settled again did
the leader's pressure cell do the same. A test deadline let the host
stage the cancellations by pausing each app. The timings below start
at OPEN, excluding that delay. The direct pull ends at commit and the
owner pull at the last ACK.

On the control, the direct follower discarded its reservations but
sent no retry in the 30-second observation window. The harness accepted
the control's original −5 refusal for this check. The change reports −9
on each side and keeps both pressure apps alive.

In one fresh pair on the change, the direct pull took 65,669 µs for
2,010 entries and APPLY took 29,461 µs for 1,000 entries. Both peers
refused once and converged without reconnecting. Each reopened with
3,020 rows after ten more local writes. These are smoke samples.
An earlier setup run stalled with stale generated G linked against
the new runtime. The measured pair used a rebuilt source graph.

[The worker probe](../../tests/kvr_repeat.py) gives a leader the same
root 1,000 times during one turn. After the last OVER and one second of
silence it launches [spawn](../../tests/spawn.c), waits for completion
and watches the existing peer socket for a further second. The control
produced traffic. The change produced zero bytes and zero extra rounds.

## Memory

| Compiled size in bytes | Control | Change |
|---|---:|---:|
| Volatile state per Space | 144 | 152 |
| G Store | 176 | 176 |
| G main frame | 86,808 | 92,584 |
| G owner reader | 416 | 416 |

The first row is `ostore_host_record_size` from the Bedrock store object.
The other rows use Clang record layouts of the generated replicator.
One device arm covers all 64 stores. No further grant, CQ entry type
or revision slot is needed.

## Hello

Three alternating control and change pairs on disposable stores
before and again after covering fragmented spill resumption.
Each boot ran one million synchronous NOPs and one million batched
NOPs, 1,000 per doorbell. Values are ns per operation in run order.

| Operation | Control | Change |
|---|---|---|
| Synchronous | 3979, 5079, 4539 | 4833, 5019, 3522 |
| Batched | 15, 36, 8 | 45, 70, 9 |
| Synchronous after review | 1183, 1316, 1495 | 1286, 1740, 1546 |
| Batched after review | 6, 8, 8 | 6, 12, 7 |

The variation under load precludes a speed comparison. No budget changes.
