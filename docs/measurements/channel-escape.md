# 2026-12-14, Channel placement, escape analysis and admission

Garden `154713a2` plus the [prefilled boot test](../../src/tests/channel_boot.g).
The experiment covers M1 and B2, [Channel placement](../cells_plan.md#3-channel-placement).
The diagnostic ran in a separate host compiler. For each of 276 roots
per run, its generated C matched the ordinary build byte for byte.

## Result

The 18 `sys.*` roots and the generated `system.main` desktop reach
**78 distinct construction sites**. Of these, 51 stay in the cell,
21 have a Bedrock requirement in every root, and six have at least
one inconclusive use. Two of those six have a definite export in
another root. A private result establishes confinement in this analysis.
Lowering it directly also requires equivalent admission and ownership.

| Inputs | Always private | Always Bedrock | Always inconclusive | Varies by root | Sites |
|---|---:|---:|---:|---:|---:|
| System programs on merged main | 51 | 21 | 4 | 2 | 78 |
| System programs with the G4 clipboard sources | 51 | 13 | 4 | 2 | 70 |
| All roots, sites in `src/sys` or `src/std` | 48 | 22 | 3 | 21 | 94 |
| All roots, sites in `src/tests` | 144 | 209 | 29 | 0 | 382 |
| QUIC and store fixture sources | 123 | 34 | 13 | 0 | 170 |

The last three rows partition the 646 source sites on main. Some library
code is reached only from tests. For example, the token in
[`std.vault.link`](../../src/std/vault.g#L161) stays private in system
programs. In [the membership fixture](../../tests/fixtures/fs-store/vault_member.g#L336)
a copy of the link travels in Setup to another program. Decide per
compiled root. A function can operate on either kind of endpoint.

The 3,215 emitted constructors include repeated uses of the same source.
There are 1,650 private, 646 Bedrock and 919 inconclusive copies. In
system programs alone the counts are 191, 27 and 87. The large number
of repeated filesystem helpers makes site and copy counts quite different.

## Analysis

Enumerate `_build/lang mains src`, the additional test roots in the QUIC
vector and store fixture trees built by `gmake`, and the desktop entry
`sys.desktop.root.run (binary platform.SOURCE)`. For each root, join
the typed nodes visited by [the ownership walk](../../lang/roots.c)
to the constructors [emitted in C](../../lang/cco.c) by syntax node.
Record the message layout and constant depth separately. Count each
emission, then group by source path and line. Each line in these trees
identifies one construction.

Start with one origin per constructor, shared by both ends. During the
existing ownership walk, record moves, clones, argument and result flow,
block captures, globals, assignments, branch results, and the bindings of
loops and select cases. Include writes through references. A coroutine
argument stays in the same cell unless its callee exports it. A program or
cell spawn exports its arguments. Raw gifts, raw sends and loans require
Bedrock. Imported endpoints already live there.

For each possible carrier, connect its sends to the values its receivers
can obtain. Iterate until no origin changes. Propagate a requirement on a
queue to the endpoints its messages can carry, transitively. A private
queue alone imposes no export. A choice between carriers that all require
Bedrock still exports the message. Otherwise a merged origin at a boundary,
an unresolved carrier or a mailbox operation without a clear origin
is inconclusive.
If direct lowering loses a proof, repeat propagation from every additional
Bedrock choice. Never depend on inspecting a live queue.

| System programs on main | All private | All Bedrock | At least one inconclusive use |
|---|---:|---:|---:|
| Flat aggregates, treat every endpoint sent as a possible escape | 33 | 7 | 38 |
| Connect sends and receives by carrier | 40 | 10 | 28 |
| Also distinguish the outer field | 48 | 21 | 9 |
| Keep two fields | 51 | 21 | 6 |
| Keep three fields | 51 | 21 | 6 |

Keep two field names and merge deeper paths. The second name recovers
`std/scene/host.g:405`, `sys/desktop.g:15` and `sys/home.g:37` as private.
The third name changed no classification in either corpus.
Merge array indices, repeated calls
and generic uses at the same syntax node within a root. Treat a lost
field suffix as unknown. The experiment is flow-insensitive. It does
not establish soundness for every G program or justify specialization.
A production pass must fail closed on an unhandled use or exhausted
analysis space.

### System sites on main

Paths below start at `src/`. Line numbers identify the constructors in
the measured revision. The groups count a site once.

| Private use | Sites |
|---|---|
| Local coordination and events | `std/start.g:27`, `std/wgpu.g:198`, `sys/ap/account.g:80`, `sys/clipboard.g:127` |
| Replies carried by other private queues | `sys/ap/link.g:70`, `sys/fs/copy_import.g:17`, `sys/fs/membership/journal.g:590,613,636,690`, `sys/fs/shared.g:52` |
| Coroutine and local helper arguments | `std/http3/peer.g:125,146,184`, `std/scene/host.g:405`, `std/vault.g:161`, `sys/ap.g:571,785,787,792,901,902`, `sys/ap/account.g:287`, `sys/ap/link.g:243,330`, `sys/ap/store.g:439,456`, `sys/clipboard.g:726` |
| Desktop, service and worker queues | `sys/desktop.g:15,614`, `sys/fs.g:1028,1030,1034,1037`, `sys/gateway.g:196,198`, `sys/gpu.g:513`, `sys/home.g:37,47,151`, `sys/home/llm.g:116`, `sys/llm.g:95,137,140,279,280,446`, `sys/quic.g:729`, `sys/ui_gallery.g:20,21`, `sys/vault.g:852` |

| Bedrock requirement | Sites |
|---|---|
| Raw sends or gifts | `std/ui/image.g:68`, `sys/desktop/root.g:18,21,28,35`, `sys/gpu.g:236`, `sys/quic.g:110` |
| Spawn Home and carry its frame writer | `sys/desktop/root.g:34,36` |
| Replies, offers and grants to imported endpoints | `std/quic.g:46,71`, `sys/ap.g:659`, `sys/gpu.g:258,259,336,337`, `sys/quic.g:109,268,269` |
| Both streamoffer carriers require Bedrock, either imported or the exported writer at line 269 | `sys/quic.g:284,285` |

| Inconclusive use | Why |
|---|---|
| `sys/fs/shared.g:112,113` | The provider for putobject can be supplied from outside or served locally. Both pairs definitely cross in `sys.fs.invite.delivery.main`. |
| `sys/fs/transfer.g:174,175`, `sys/fs/web_read.g:80` | The provider receives Open with the reply writer and done reader. The web body reader travels back in Offer. A local provider coroutine does not establish where its caller's reply goes. |
| `sys/home.g:36` | The local scene writer and a remote writer reach shared UI code. The pass cannot exclude the raw asset send in `std/ui.g:3363`. |

In the clipboard comparison, overlay the three changed G files from
`d86b0791` on the same tree, including the fixture trees. All six old
desktop pairs and three GPU pairs disappear. The new frame pair at
`sys/desktop/root.g:13` is a raw gift to init. The
[launcher](../../src/tests/channel_boot.g) and [reader](../../src/tests/channel_home.g)
preserve the original two-record example independently of desktop startup.

```mermaid
flowchart LR
    C["control reader and ready writer"] -->|first record| Q["boot FIFO, depth 2"]
    R["request writer and reply reader"] -->|second record| Q
    Q -->|reader passed to spawn prog| H["channel_home"]
    H -->|both records in order, then EOF| U["use all four endpoints"]
```

All six constructions in `sys/llm.g` stay private, including the delivery
queue in `bindclient`. Both `tests.ping_pong` pairs stay private. Both `tests.ping` pairs
cross at cell spawn. The boot test needs five Bedrock pairs, the
promotion test two and the program spawn test five, including the
helper call.

Following the 29 inconclusive sites in `src/tests` by hand gives 28
Bedrock and one private. Keep these separate from compiler results.

- In [link.connect](../../src/tests/link.g#L16), nine delivery writers
  go to the far cell. The near cell gives back the offer writer. The
  other 13 pairs supply readers in offers sent through that writer.
- Four pairs in `lend.g` (85, 86, 386, 393) share loan helpers and two
  in `select_send.g` (12, 15) share a spawn helper. Each caller uses
  the same boundary.
- The [delayed reply](../../src/tests/fs_client.g#L30) shares session
  storage with an exported reply. Its test substitutes a private reader
  and retains the writer in the calling coroutine.

## Local support

All 13 sites below are private in the experiment. A descriptor alone
does not establish that the fixed payload fits.

| Constraint | Sites |
|---|---|
| No wire layout | `std/wgpu.g:198` Event, `tests/co_tail.g:47` buffer, `tests/select_recv.g:323,337` Gift and optional bytes |
| Fixed payload exceeds 4,000 bytes | `sys/ap.g:787` optional Profile (5,936), `sys/ap/account.g:287` Candidate (5,944), `tests/clipboard_commit.g:162`, `tests/clipboard_receipts.g:67` and `tests/clipboard_snapshots.g:165` Frame (4,008), `tests/queued_wait.g:40` (4,080) |
| Declared depth exceeds 16 | `tests/mail_grants.g:212` (17), `tests/room.g:38,134` (64) |

The gateway now constructs an array of bytes and a boolean. The
optional byte array in this corpus is in `tests.select_recv`.
Variable payload size, present optional attachments and authority need
a separate admission rule even for a private result.

## Admission controls

Compare ordinary creation with Bedrock creation on an empty pair in
separate VMs. Use the same send, receiver and payload in both runs.

| Operation | Direct | Forced Bedrock |
|---|---|---|
| Forward a received Memory loan into a depth-three queue | Received 4,096-byte grant | Send returned false |
| Send a clone of the queue's own reader | Accepted | Refused |
| Send a separate clone of the queue's writer | Accepted | Accepted |
| Poll a depth-one queue with a [2,052-byte web body](../../src/sys/fs/web_read.g#L80) and no taker | Default | Buffered |
| Poll an ordinary parked sender | Received 99 | Received 99 |
| Poll a send after canceling a reader while keeping an alias | Default | Default |

In both loan runs the lender regained the grant. In both LLM runs the
client queue was in Bedrock. Vary the internal delivery queue used by
`bindclient` and `deliver`. After 24 cancellations and slot reuses, the
two earlier messages drained first, then the control reply for request 12.
No canceled piece preceded it. This agrees with the
[cancellation rule](../lang.md#handles).

The web provider creates the body queue locally, but sends its reader
back through a caller-supplied reply writer. The current local FIFO
reserves 1 KiB per slot, shared across its depth. Even if a caller
proves private, a placement change can therefore change a ready case.
The [proposed admission rules](../cells_plan.md#admission-before-lowering)
also affect `buffered`, `retry_writer`, `own_reader`, `nine` and
`oversized` in [tests.lend](../../src/tests/lend.g).

## Same-cell control

M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages, Linux 7.3.3 with
4 KiB pages, process cells without nesting. Repeat the
[placement method](channel-placement.md#method) in six separate
incognito VMs, A B B A A B. Each boot checks one million round trips.
A uses the ordinary runtime. B creates the empty Bedrock pair in
generated C before the constructor returns. No queued value moves.

| Path | Round trip in ns, three boots | Median | Exits per boot | Original median |
|---|---|---:|---:|---:|
| Direct | 17.76, 18.75, 18.50 | 18.50 | 7 | 19.40 |
| Forced Bedrock | 4,917.38, 4,925.34, 4,910.74 | 4,917.38 | 4,000,015 | 4,721 |

These controls measure the choice of path. The production compiler
and runtime did not change.
