# 2026-12-15, K4 raw owner replies, idle exits and reader storage

[Usual M5 Max host and Garden VM](README.md#the-usual-machine), EL0,
incognito disks. Five alternating pairs on the same direct-entry image
at `5377ea29`. Compare its one-second sweep with typed readers on that
base. Both ran the same instrumented local peer. The fixture granted
DUPLICATE to both versions because the sweep needed it. The new starter
can drop that right.

In [kvrbinding.c](../../tests/kvrbinding.c) run with `first=2` as in
[the recipe](../kvr.md#7-programs). After the excess offer closes in
`fill`, allow 100 ms to settle. Read cell zero's `exits` with
`SYS_INSPECT_CELLS`, wait 2,200 ms and subtract the first reading from
the second. Use `build_now()` immediately after dropping the first
owner's SEND and again after observing CLOSED on its retained RECV.
No peer traffic occurs in this interval.

| 64 live owners | vCPU exits per 2.2 s, all five | SEND drop to observed CLOSED, µs in run order | Median µs |
|---|---:|---|---:|
| Mailbox sweep | 142 | 697861, 700163, 696422, 700274, 699633 | 699633 |
| Typed readers | 0 | 84, 105, 75, 74, 61 | 75 |

Closure with the sweep depends on the phase of the deadline. This
measures an idle peer at one phase. A stalled main loop can delay
consumption of a result.

## Continuous Space changes

A separate local peer trial opened one idle owner, retained a RECV
clone and armed it for CLOSED. Create and commit 512 public Spaces
individually, dropping their handles. Drop the owner's SEND after
commit 128. Check events after each commit without waiting. These
metadata-only births keep scans pending even after the store table fills.

In three alternating pairs the initial typed reader loop failed to
observe closure by commit 512 each time. With a yield after each
change scan and priority for pending replies, the peer observed
closure at commits 162, 191 and 172. The final loop repeated
the 64-owner idle trial once with zero exits and 71 µs to CLOSED.

## Fitting 64 readers

Before changing the shared limit, vary `G_CHANNELS_MAX` in the generated
replicator C alone. Fill the table and attempt one more offer. The
first three probes used `6c854ae9` with collection discovery. The last
two used the direct-entry compiler's duplex `std.mailbox.split`. These
are single capacity trials per configuration. Frame sizes are Clang
record layouts for `g_fr_readowner` with the app flags and
`-Xclang -fdump-record-layouts -fsyntax-only`.

| Input per reader | Reader frame | Observed limit |
|---|---:|---|
| Variable byte array | 440 B plus one data stack | At 68 headers the 62nd reader ran out of stacks. Three of 64 already reserved. |
| Mailbox Packet | 8,528 B | Header exhaustion at 67, passed at 68 |
| Fixed 32 bytes as a separate boot reader | 464 B | At 68 an extra offer exhausted headers before admission. Passed at 69. |
| Fixed 32 bytes on a duplex Channel | 464 B | Passed at 68 |
| Five-field Sync record on a duplex Channel | 416 B | Header exhaustion at 67, passed at 68 |

A duplex owner occupies one header only after admission. Boot, peer,
Space changes and the unbuffered handoff occupy four more. A shared
reply writer loses the identity of a closing owner. Nonblocking reads
leave no receive credit. Even spelling out 64 select cases would still
need 67 headers. Raising the shared limit by four adds 512 B to the
replicator's static table (128 B per header), 480 B to tests.ping
(120 B per header), and up to four more entries per full table walk.
The buffer arenas stay the same size.

The 64 typed readers use 26 KiB of frames, no additional data stacks
and 64 of the 127 coroutine slots beyond main. Their frames fit in two
16 KiB allocator runs. Each Packet frame would need its own run, 1 MiB
in total. The 48-byte handoff carries a slot, serial and Sync. Each
reader can hold one result while the main loop is busy. The separate
[batch Memory budget](../kvr.md#5-owners) is unchanged.
