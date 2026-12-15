# 2026-12-14, K4 raw link progress, cost of rescanning unrelated drops

[Design and acceptance](../kvr.md#progress-without-cell-exits) ·
[Discovery measurements](kvr-discovery.md)

A sender can exit with a queued grant still excluding a direct writer.
A creator can publish a tree, then close its grant and allow a direct
pull without exiting. A follower that regains write access still needs
the leader to give it a turn.

## Direct admission

Run from the repository root after `gmake` on a Mac.

```sh
./run.sh incognito=1 replicator=0 _build/tests/kvrprogress.bin
```

The [probe](../../tests/kvrprogress.c) occupies the raw slot. A cooperating
app tells it when to try the production KVTS puller against an in-memory
peer. The app awaits its own sender to establish the ordering. The probe
never reads a global exit. It verifies each successful commit by reading
the root through a short-lived snapshot. Look for `kvrprogress: ok`
and cell 0 exit 0.

| Action | Result |
|---|---|
| Publish a tree and a private sibling while the app runs | Direct pull returns BUSY and id-only open of the sibling fails |
| Close the app's grant | One row lands while the app waits |
| Move the grant through a worker into a Channel with zero receive credit, then let the worker exit | Still BUSY |
| Drop the last reader and discard the queue | A second row lands |
| Repeat and deliver the message to the app | BUSY in the queue and in the app's table |
| Drop the received grant | A third row lands |

```mermaid
sequenceDiagram
    participant S as Sender
    participant Q as Channel
    participant A as App
    participant R as Raw replicator
    S->>Q: Move grant, then exit
    R->>R: Direct pull returns BUSY
    Q->>A: Deliver grant
    R->>R: Direct pull still returns BUSY
    A->>A: Drop grant
    A->>R: Test barrier
    R->>R: Pull, commit and verify the root
```

These barriers establish when a retry can work. Automatic wake delivery
remains open. With explicit store bindings the direct writer only needs
to learn when the last conflict may have cleared. A binding offer can
also supply a route. Bedrock checks exclusion again on every writable map.

### Cost of rescanning on unrelated drops

An earlier instrumented version at `8a053ffb` held one tree blocked for
1,000 READ clone/drop pairs on a different public Space. A depth-one
Channel stood in for a pending indication. The writer sent once per pair
with NOW, counting FULL as coalesced. In one run it finished the burst
before the reader took credit. In the other the reader acknowledged
each pair before the next. These counts measure delivered indications.
They do not measure scheduler wakeups.

| Schedule | Indications taken | Holder scans | Inspection calls |
|---|---:|---:|---:|
| One burst | 1 | 1 | 4 |
| Spaced | 1,000 | 1,000 | 4,000 |

For a scan, enumerate SPACES and the replicator's own CAPS in 16 KiB
pages, subtracting its own grants by object. Each listing fit one page
plus the empty final request. Time just this C join with `cell_ticks`.
The five fresh boots averaged 5,249, 5,231, 5,252, 5,344 and 5,430 ns
per spaced scan. Median **5.252 µs**. This excludes owner tables,
handshakes, G dispatch and peer traffic. M5 Max, macOS 27.2, 16 KiB
host pages, Linux 7.3.3, 4 KiB guest pages, 2 GiB guest, four vCPUs,
EL0 without nesting.

Every spaced scan found the same conflict. Coalescing alone still
leaves the cost proportional to unrelated traffic. The retained probe
omits the old join. The [collection experiment](kvr-discovery.md)
measures discovery separately.

## Repeating a known root

Run `python3 tests/kvr_repeat.py`. The [wire probe](../../tests/kvr_repeat.py)
boots the production raw leader. It answers NONE, asks for a snapshot,
announces that root with CHANGED and verifies the leader reopens the
store. It returns SAME and finishes the round. An unknown hint gets
no response. The simulated follower then repeats the known root.

At `8a053ffb` the leader sent nothing for one second. Changing one byte
of the hint elicited OPEN on the same connection. The missing decision
was whether to grant a turn independently of whether the leader needed
to pull. A repeat should earn OVER without another OPEN. A refusal alone
should leave both sides quiet.

This distinction matters for two independent kinds of pressure.
[The owner fixture](../../tests/kvrretry.c) raises its own KV limit
without changing any Space grant or root. Only the owner knows when
that limit changes. [The disk fixture](../../tests/store_pressure.h)
returns reservations held by an unrelated private Space. Neither the
owner's local signal nor grant changes on the wanted store can establish
physical admission.
