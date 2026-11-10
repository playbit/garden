# K3: sync between Gardens

Status: K3 done, 2026-11-08, in the four steps of section 8. First
version 2026-11-08, after K2 (docs/kvt.md, done 2026-11-08). It replaces the K3 direction of docs/kv.md 7 and
settles the open question of docs/concurrency.md 9 on where the sync
engine runs. The normative design is docs/concurrency.md 5.1 (replicated
data, not execution: the same program on every device, each cell running
locally, persistent objects converging by sync) and docs/m6.md 2 (a port
is a Channel whose far end is the host, `sv` copying bytes). The precedent
is kvdb's pull protocol (`~/playbit/archipelago/playbit/kvdb/src/sync.rs`),
mirrored, not shared. Section 9 lists the decisions.

## Goal

Two Gardens hold the same tree (docs/kvt.md): the same hash key, each
written locally, offline as long as they like, and when a byte stream
connects them one **pulls** from the other, in work proportional to what
differs, and merges what it gets by record, last writer wins by clock, so
that both hold the same entries with the same clocks and one root hash. A
pull is one transaction: a stream that drops leaves the tree as it was.
The stream is a Channel in the cell, whatever carries it: on the Mac a
port of the console device that `vzrun` bridges to a socket, two of them
joined by `garden`; on a Pi, later, its host's TCP. Nothing in `sv` or the
cell knows which. The engine is sans-io, in the owning cell.

Observable: `_build/kvtstest` passes; two cells of `apps/kvsync` in one
Garden, over the boot Channel, end with one root hash; two Gardens on the
Mac, each running `apps/kvsync`, joined by `garden link`, end with one root
hash, which both find on their next boot.

## Scope

- **A Channel is the stream** (decision 1): `sv` gives the cell named by
  `peer=` a Channel whose far end is the peer port, as it gives the
  gateway the agent port's; bytes in are messages, messages out are bytes.
  `vzrun peer=<socket>` adds the port and `garden link` joins two.
- **kvdb's pull protocol** in Garden's bytes (decision 2): frames with a
  size, a type and flags; the puller walks the sender's tree node by node,
  fetching the members of every node it cannot prove equal, and
  merge-joins leaves at the bottom; the sender answers from a read
  snapshot.
- **The engine runs in the owning cell** (decision 3): `lib/kvts.c` is a
  pair of state machines, a puller and a server, fed bytes and asked for
  bytes by the app, as kvdb's are.
- **One session at a time on a Channel; both ways is two sessions**
  (decision 4). The app on one side starts a pull; the other side's app
  serves when it sees the request.
- **An empty root adopts the peer's tree on first contact** (decision 5);
  trees of different keys refuse each other.
- **A pull is one transaction, atomic** (decision 6), committed at the
  end, aborted by a drop or an error.
- **Out:** authentication and pairing of peers (a product question; on the
  Mac the sockets are the user's files); the directory and the lease of
  docs/concurrency.md 6 and docs/hypercell.md 3; a replicator cell that
  syncs while the owner does not run (section 8); several peers at once;
  pushing a transaction's delta as kvdb's `commit_with_delta` does;
  journaled pulls that outlive a connection (kvdb's `PreparedSync`); the
  Pi's transport; raw spaces' whole-object sync, for which
  `SYS_SPACE_SYNCED` was stored.

## 1) The model

```mermaid
flowchart LR
  subgraph A["Garden A"]
    CA["cell: apps/kvsync<br/>the tree in its store<br/>lib/kvts: puller and server"] -- "messages" --> SA["sv: the peer Channel"]
    SA -- "bytes" --> PA["console port 2"]
  end
  subgraph mac["the Mac"]
    PA --> VA["vzrun A: peer socket"]
    VA <-- "garden link a b" --> VB["vzrun B: peer socket"]
  end
  subgraph B["Garden B"]
    VB --> PB["console port 2"]
    PB -- "bytes" --> SB["sv: the peer Channel"]
    SB -- "messages" --> CB["cell: apps/kvsync<br/>the same tree, by key"]
  end
```

- **The peer Channel.** `sv` finds console port 2, "garden-peer", as it
  finds the agent port, and gives init one end of a Channel, SEND and
  RECV, which init moves to the cell `peer=<cell>` names as its boot
  capability, the way two cells hold the boot Channel; the other end is
  the port's, held by no cell.
  Bytes from the port become messages of up to `SYS_MSG_MAX` bytes; a
  message sent is written to the port whole; the port's buffer is the
  back-pressure. `sv` copies bytes and knows no frame. This is
  docs/m6.md 2 with a second port; sv/port.c is the code for both.
- **The link.** `vzrun peer=<socket>` listens on a Unix socket for the
  port, one connection at a time, a thread each way, as `agent=` does,
  but holds the guest's bytes until a connection comes where the agent's
  drops them: what a cell sends its peer must reach it. `garden link <a>
  <b>` connects to both instances' peer sockets and copies bytes between
  them until a cell of each has exited, which their gateways report on
  the agent sockets the link holds meanwhile, or its time is up (`-w`,
  60 s without it). Two Gardens on one Mac
  are two `vzrun`s and one link; two Macs are a link whose far end is a
  TCP connection, later; a Pi is a port its host's TCP feeds, in its
  milestone. The cells and `sv` are the same in every case.
- **A session** is a pull: the puller asks for the sender's root, then for
  the members of every node whose subtree it cannot prove equal to its
  own, level by level, and merge-joins the leaves it receives with its
  own in the span each remote chunk covers; every difference goes to
  last-writer-wins and a winner from the sender is written with its own
  clock, as `kvt_merge` writes (docs/kvt.md 4). `BYE` ends it; the
  puller commits. The sender answers from one read snapshot for the whole
  session, so the tree it describes is one tree. Both ways is two
  sessions, one after the other; the app decides when to pull.
- **Identity.** A tree is the same tree on two Gardens when its meta
  entry's hash key is the same; the puller's first frame carries a
  fingerprint of its key, and a sender whose key differs refuses. A
  puller whose root is empty and no tree yet adopts the sender's key and
  branch factor, with a replica id of its own, so the first sync of a
  fresh Garden needs no key to be carried by hand; a puller whose tree
  has another key is refused, since the trees could never agree on shape
  or hash.
- **Collect mode** (K4, docs/kvr.md 4): the same walk and decisions with
  no writer, every leaf that wins handed to the embedder, which applies
  it where the puller cannot write: another cell's store.
- **Work.** A node the puller has with the same hash and the same extent
  as the sender's is a subtree proved identical and skipped; every other
  remote node's members are fetched. Remote chunks partition the key
  space, so every local-only key falls inside some fetched span and is
  seen at the leaves, which is why the walk is driven by the sender's
  nodes and not merge-joined at the branches as `kvt_diff` is. Bytes and
  round trips are proportional to the differing chunks and the levels
  above them. An empty puller gets every leaf streamed in one answer.

## 2) The frames

Every frame is `size` (4, the whole frame), `type` (2), `flags` (2, bit 0
MORE: the frame continues in the next of the same type), then the
payload; little-endian but the clock, big-endian as everywhere in the
tree. A frame is at most `KVTS_FRAME_MAX` bytes, which holds one leaf of
the largest value with room to spare; frames cross messages of
`SYS_MSG_MAX` bytes and the state machines reassemble them. A frame
malformed in any way ends the session with an error on the side that saw
it, never a fault: everything a peer sends is untrusted.

| type | from | payload |
|---|---|---|
| `PULL` 1 | puller | version (2) = 1, `branch_factor` (1), `empty` (1): 1 when the puller's root has no tree, `fingerprint` (8): the first 8 bytes of SHA-256 of the hash key, `root_hash` (32), `clock` (8) |
| `ROOT` 2 | sender | `status` (1): 1 SAME, 2 DIFFERS, 3 SNAPSHOT (the puller was empty: `LEAVES` follow), 4 REFUSED (another key or version), `levels` (1), `branch_factor` (1), zero (5), `root_hash` (32), `clock` (8), `hash_key` (32: for an empty puller to adopt) |
| `NODES` 3 | puller | `level` (1), zero (1), `key_len` (2), the node's key, 0 bytes for the anchor: the members of this node's chunk are wanted |
| `MEMBERS` 4 | sender | `level` (1) of the members, zero (1), `count` (2), then `count` members: for a level above 0, `key_len` (2), the key, `hash` (32); for level 0, `key_len` (2), `entry_len` (4), the key, the leaf's stored value whole (hash, flags, clock, value). MORE when the chunk continues |
| `LEAVES` 5 | sender | as `MEMBERS` at level 0 for the whole tree, MORE-chained: the snapshot |
| `BYE` 6 | puller | nothing: the session is over |
| `ERROR` 7 | either | `reason` (2): what was wrong; the session is over |
| `NEXT` 8 | puller | nothing: the next frame of the stream on top |

Constants, in `lib/kvts.h` with their reasons: `KVTS_VERSION` 1;
`KVTS_FRAME_MAX` = `KVT_HEADER` + `KVT_VALUE_MAX` + 1,024, one leaf of the
largest value and its framing; `KVTS_MEMBERS_MAX`, as many members as fit
a frame; `KVTS_E_KEY`, `KVTS_E_VERSION`, `KVTS_E_FRAME`, `KVTS_E_PEER`
(the peer sent `ERROR`), `KVTS_E_STATE` (a call out of order).

## 3) The puller

```mermaid
sequenceDiagram
  participant P as puller (cell A)
  participant S as server (cell B)
  P->>S: PULL: fingerprint, root hash, levels, clock
  S-->>P: ROOT: SAME, DIFFERS or SNAPSHOT, the sender's root hash and clock
  loop every remote node not proved equal, top level down
    P->>S: NODES: level, key
    S-->>P: MEMBERS: the chunk's members, MORE-chained
    Note over P: branches: compare each with the local node at its key#59; leaves: merge-join with the local leaves in the chunk's span#59; winners written with their clocks
  end
  P->>S: BYE
  Note over P: kvt_commit#59; the app's cell_commit
```

- **`kvts_pull_begin(p, t, root, now_ms)`** opens the local reader on the
  committed root and the writer on it, as `kvt_merge` does, with the clock
  held back until `ROOT` brings the sender's; then `PULL` is ready to go
  out. **`kvts_pull_out(p, buf, cap)`** gives the bytes to send, as many
  as fit, 0 when nothing is pending; **`kvts_pull_in(p, bytes, len)`**
  takes bytes from the peer in any fragmentation and runs the walk as far
  as they allow; **`kvts_pull_status(p)`** is WORKING, DONE or an error;
  **`kvts_pull_finish(p)`** commits the transaction when DONE, the count
  applied, and aborts it otherwise. A frame malformed, a key that is not
  the sender's, a member out of order, a level that is not the one asked
  for: the error, the writer aborted, `ERROR` to send.
- **The walk** is a frame per level on a stack of `KVT_LEVELS_MAX` + 1: the
  remote node whose members are being read (its key and its extent, the
  next remote key at that level or the parent span's end), a local cursor
  on the committed tree at the members' level, and the member at hand.
  At a branch level, each member is compared with the local node at the
  same key: the same hash and the same extent (the next member's key is
  the next local node's key) is skipped; anything else is a `NODES`
  request for it and a frame below. A member is handled once its
  successor is in hand, so a `MORE` boundary waits for the next frame. At
  level 0 the members are merge-joined with the local leaves in the
  remote chunk's span, and every difference is decided as `kvt_merge`
  decides: the higher clock, an entry over none, the higher hash at a tie;
  a winner from the sender is `kvt_put_clocked` into the writer. One
  request is outstanding at a time; the requests are depth first.
- **The snapshot.** A puller with an empty tree, or none, says so in
  `PULL`; the sender answers SNAPSHOT and streams every leaf as `LEAVES`,
  which the puller writes one by one, adopting the sender's key and branch
  factor first when it had no tree (`kvt_init` with the sender's key and
  a replica id of its own, derived as `cell_store_tree_key` derives one).
  No walk, one round trip.
- **The clock.** The puller's transaction clock is the receive rule
  (docs/kvt.md 2) over the sender's root clock from `ROOT` and `now_ms`;
  every entry it writes keeps the sender's clock.
- **Bounds.** One frame in each direction in buffers of `KVTS_FRAME_MAX`,
  the stack of frames, and the local cursors: no allocation. The number
  of requests is bounded by the sender's nodes, the bytes by its leaves.
  A frame carries at most `KVTS_MEMBERS_MAX` branch members, and the
  puller asks for the next with `NEXT` once it has handled them, which
  may be after descents into some of them; the server keeps a stream per
  level for that (section 4).

## 4) The server

**`kvts_serve_begin(p, t, root)`** opens a reader on the committed root,
one snapshot for the session; **`kvts_serve_in`** takes the puller's
bytes and prepares the answer; **`kvts_serve_out`** gives it;
**`kvts_serve_status`**; **`kvts_serve_end`** closes the reader, after
`BYE` or an error. A `PULL` with another key or version is answered
REFUSED and the session ends; a `NODES` for a node the tree lacks, or at a
level it does not have, is `ERROR`. The members of a chunk are read with
one cursor and written into frames as they fit, `MORE` between them, the
next frame on `NEXT`. A `NODES` that arrives while a stream waits for
`NEXT` is the puller descending into a member it has: it pushes a stream,
and the one below resumes when the puller's `NEXT` comes after the inner
chunk is sent; the stack is one stream per level. Serving is reading: the
writer is free for the app, and a second puller waits for the session's
end, since one session at a time is the rule.

## 5) In a cell

- **The peer Channel** is the boot capability of the cell `peer=<cell>`
  names: its end of a Channel whose other end is the peer port, with
  SEND and RECV, as a cell's end of the boot Channel to another cell is.
  Messages on it are bytes for `kvts_*_in`; `kvts_*_out` fills a buffer
  the app sends in pieces of `SYS_MSG_MAX`. The loop is one `WAIT`, as
  the gateway's is. No boot message and no new kind: a program that
  syncs over the boot Channel syncs over the peer Channel unchanged.
- **`apps/kvsync`** holds a tree in its default store's root 0 and the
  peer Channel, or, beside a second `apps/kvsync` in one Garden, the boot
  Channel between the two cells, which carries the same bytes. Each side
  says HELLO with the replica id its store's id and the store's identity
  give it (docs/kvt.md 5: one image in two Gardens is one tree key and
  two replica ids); the lower id
  makes its root a tree when it is none, writes a few entries of its own
  and serves the higher's pull, which adopts the tree, writes its own
  entries and serves the lower's pull back; both exchange their root
  hashes, which must be one, print the applied counts and the frames and
  bytes each way, and commit heap and store. So two Gardens that find
  each other sync without being told who starts, in one Garden and
  between two alike. The next boot does it again on top. With
  `tools/corrupt.sh` nothing new: a pull is a transaction of the store
  like any other.
- **`sv`**: `peer=<cell>` as `gateway=`, read by init; sv/port.c, sv/agent.c
  generalized to a port per purpose, the agent's and the peer's, each a
  Channel; a port whose endpoint's last RECV capability has gone reads no
  further (docs/mailbox.md 13, decision 18). `vzrun
  peer=<socket>`: port 2 and its socket. `garden link <a> <b>`: the copy
  loop; `garden boot` passes `peer=<cell>` to `sv`, asks `vzrun` for
  the port at every boot (a root of the boot space may name a
  replicator, and a restart keeps `vzrun`'s devices), and gives a named
  instance a store image of its own,
  `_build/<name>.store.img`, since two Gardens cannot share one. The
  store's superblock gains an **identity**, 16 random bytes drawn at
  format (docs/store.md), which every cell's boot info carries and the
  replica id mixes in. No new op.

## 6) Programs

- **`lib/test/kvts_test.c`**: two stores in one process with a tree of the
  same key, edited apart with the model of lib/test/kvt_test.c; a pull
  through a pipe that delivers bytes in random fragments, one byte at a
  time at the smallest; after a pull one way and then the other, one root
  hash, the entries last writer wins predicts, every clock kept, and
  `kvt_verify` on both; the snapshot for an empty puller and the adoption
  of the key; a puller of another key refused; hostile input: every frame
  truncated, oversized, out of order, of an unknown type, with a bad
  level, a key out of order, a member too long, must end the session with
  an error and never fault; a pull abandoned half way leaves the tree as
  it was; the bytes and frames of a pull 10 and 1,000 entries apart
  recorded.
- **`apps/kvsync`**: section 5.
- **`apps/kvsyncbench`**: the numbers of acceptance 4: a snapshot of
  10,000 entries into an empty peer, then pulls 10 and 1,000 entries
  apart, each in frames and bytes each way, round trips and time, over
  the boot Channel beside itself or through `garden link`; nothing is
  committed, so a run starts over.
- **`garden link`**, and `garden boot -n a gateway=0 peer=1`.

## 7) Acceptance

1. `_build/kvtstest` passes on every build under the sanitizers, with
   every check of section 6.
2. Two `apps/kvsync` in one Garden: both print one root hash after the two
   pulls; a reboot of both prints it again.
3. Two Gardens on the Mac, `garden boot -n a gateway=0 peer=1
   _build/apps/gateway.bin _build/apps/kvsync.bin`, the same as `b`,
   `garden link a b`: both print one root hash; `garden halt` both;
   booted and linked again, both print one hash over the entries of both
   boots.
4. docs/measurements.md has: a pull 10 and 1,000 entries apart between two
   cells, in frames, bytes, round trips and time; the snapshot of 10,000
   entries; the same through `garden link` between two Gardens.
5. `apps/hello`, the K1 and K2 apps, `apps/gateway` and `garden`
   unchanged.
6. `lib/kvts.c` allocates nothing, every buffer is fixed, every loop is
   bounded, no function recurses, and nothing a peer sends can make a
   cell fault.

## 8) Order of work

1. `lib/kvts.h` and `lib/kvts.c`: the frames, the server, the puller's
   walk and the snapshot; `lib/test/kvts_test.c`; the `Makefile`. Observable:
   acceptance 1. Done 2026-11-08. Two things the test found. A chunk's
   members come in frames of `KVTS_MEMBERS_MAX`, and the puller descends
   into a member before it has the chunk whole, since holding a chunk
   would not be bounded; so the server keeps a stack of streams, one per
   level like the puller's frames: a `NODES` during a stream pushes
   another, and `NEXT` resumes the one on top once the inner one is sent.
   And an empty puller whose sender is empty too gets SAME, not a
   snapshot of nothing. The protocol gained `NEXT` (8) for the flow
   control the stack needs. The leaves of a pull are decided by point
   lookups, not a merge-join: a pull never removes what only the puller
   has. Six seeds at branch factors 2, 4 and 32, fragments of 1, 17 and
   4,096 bytes, a hundred sessions, two hundred rounds of hostile bytes,
   in 2.6 s under the sanitizers. Ten thousand entries ten apart pull in
   5 frames and 9.5 KB, a thousand apart in 38 frames and 105 KB, the
   snapshot in 2 frames and 950 KB.
2. `apps/kvsync` over the boot Channel between two cells. Observable:
   acceptance 2. Done 2026-11-08. The two cells are one image with
   `fork=1`, so the second runs on forks of the heap and the store and the
   two stores are two, under the same key once the higher side has
   adopted it. Each side says HELLO with the replica id its store's id
   gives it; the lower makes its root a tree when it is none, writes its
   entries and serves, the higher pulls, adopts, writes and serves, the
   lower pulls back; both exchange their root hashes, which agree, over 6
   entries on the first boot and more on each after, since the heap's
   boot count commits with the store. The fork is new on every boot, a
   copy of the first cell's store at that moment with a new id, so the
   second side is a fresh replica each time, which is the harder case.
3. `vzrun peer=`, `sv` `peer=` and the peer Channel, `garden link`; two
   Gardens. Observable: acceptance 3. Done 2026-11-08. Two things the
   step settled. The peer Channel is the cell's boot capability, not a
   boot message: apps/kvsync ran unchanged from step 2 and `cell/sys.h`
   gained no kind (decision 10). And two Gardens running one image
   derived one replica id from one store id, so the store got an
   identity, 16 random bytes in its superblock, drawn at format or at
   the first open of a store from before, which the boot info carries
   and the replica id mixes in; the tree key stays the store id's alone,
   so the two Gardens hold one tree (decision 11). sv/agent.c became
   sv/port.c, a port per purpose; a port whose cell has exited reads no
   further; the boot Channel between cells 0 and 1 is not made when
   either holds a role's capability (it would have replaced the
   gateway's boot endpoint). `vzrun`'s peer bridge holds the guest's
   bytes until a link comes, where the agent's drops them. `garden boot`
   gives a named instance its own store image. Two Gardens, `garden link
   a b`: one hash over 6 entries in 24 ms on the first boot, 650 and 449
   bytes each way; over 12 in 25 ms on the second, 1,192 and 911.
4. The measurements, AGENTS.md, docs/concurrency.md 5.1 and 9.
   Observable: acceptance 4 and 5. Done 2026-11-08. `apps/kvsyncbench`
   gives the numbers and docs/measurements.md "K3 step 4" has them: the
   snapshot of 10,000 entries in 2 frames and 850 KB, 154 ms over the
   boot Channel and 163 ms through `garden link`; 10 apart in 6 frames,
   9 KB and 1.0 ms, 1,000 apart in 45 frames, 96 KB and 25 ms, the link
   adding about 80 µs to a round trip. `apps/hello`, the K1 and K2 apps,
   `apps/gateway` and `garden`'s commands run as before.

Each step builds and runs `apps/hello`. `cell/sys.h`'s new boot message
and `sv`'s port code are high blast radius and get human review.

Later, not in K3: a **replicator cell** that holds the peer Channel and
syncs every tree store of the Garden, whether its owner runs or not,
which needs a reader in another cell, the mapping at the committed
revision of docs/hypercell.md 2: that is K4, [docs/kvr.md](kvr.md).
Further out: pushed deltas when a transaction commits, so that connected
Gardens converge without a walk; journaled pulls that survive a dropped
connection; the directory that says which Garden has which tree and the
lease for raw spaces; the Pi's transport.

## 9) Decisions

Proposed 2026-11-08. What else was considered is in parentheses.

1. **A Channel is the stream, a console port carries it, `vzrun` bridges
   it to a socket, `garden` joins two.** It is docs/m6.md 2's port a
   second time: the cell and `sv` know bytes and messages, and the Mac
   already has the network. (A virtio network device and TCP in the
   Garden kernel: a network stack in a kernel built from tinyconfig, and
   sockets in `sv`, for a first version that runs on one Mac; it may yet
   come for the Pi, which has a host with TCP to feed a port the same
   way. The agent port itself, with `garden` relaying sync frames between
   instances: the gateway is the agent's body and sync is not the agent's
   business.)
2. **kvdb's pull protocol, in Garden's bytes.** The walk, the frames with
   MORE, the snapshot for an empty receiver, the refusal of another key.
   (A push of every transaction's delta: kvdb has it too, as the second
   mechanism; the pull alone converges and is the one that handles a
   fresh Garden.)
3. **The engine runs in the owning cell.** The cell has the tree, the
   Channel and the clock; `sv` stays bytes. (In `sv`: it would parse the
   tree. A replicator cell: it needs a reader in another cell, which the
   store does not have yet; section 8.)
4. **One session at a time on a Channel; both ways is two sessions.**
   Frames need no role tag and the two state machines stay simple. (Two
   sessions interleaved on one stream, with a role in every frame.)
5. **An empty root adopts the peer's tree.** A fresh Garden syncs with no
   key carried by hand, and `cell_store_tree_key` stays the key of a tree
   that is born here. (The key configured on both sides, kvdb's way: a
   step every program would repeat.)
6. **A pull is one transaction, atomic.** A dropped connection leaves the
   tree as it was; the next pull starts over, in work proportional to the
   difference again. (A journal of what arrived, kvdb's `PreparedSync`:
   a second buffer to bound, for connections that drop often, which a
   Unix socket on one Mac does not.)
7. **The walk is driven by the sender's nodes.** Remote chunks partition
   the key space, so every local-only key is seen inside some fetched
   span, and no branch-level merge-join is needed over a wire. (A two-sided
   walk as `kvt_diff`'s: it would need the sender's previous node's
   members whenever the puller has a node the sender lacks.)
8. **One request outstanding at a time, depth first.** The state is one
   frame each way and a stack. (Batched requests, kvdb's: fewer round
   trips, the refinement once the measurement says the round trips cost.)
9. **`SYS_SPACE_SYNCED` stays unread.** It was stored for raw spaces'
   whole-object sync under a lease, which is not this; it is not deleted,
   since the store's format is the contract. (Reading it to mean "this
   store's root 0 syncs": a policy `sv` would then have to carry out.)

10. **The peer Channel is the boot capability, not a boot message.** A
    cell that syncs over the boot Channel to another cell syncs over the
    peer Channel unchanged, and `cell/sys.h` gains nothing. (`SYS_BOOT_PEER`
    on a boot endpoint, as the gateway's AGENT: a cell that is also a
    client of the compositor or the gateway could then hold a peer too;
    none does, and `sv` refuses the combination.)
11. **The store has an identity, and the replica id mixes it in.** Two
    Gardens running one image derive one tree key from one store id,
    which is right, and would derive one replica id, which is not; the
    identity, 16 random bytes in the superblock, tells them apart and is
    born with the store, as a replica is. (A replica id the program
    draws and keeps in its heap: every program would repeat it, and
    `cell_store_tree_key` would lie. A random id per boot: the clocks
    would name a different replica every boot.)

Settled in step 2: the lower replica id serves first and the higher pulls
first, so that two Gardens that find each other sync without being told
who starts. Settled in step 3: `garden link` to an instance whose socket
has no listener fails at once, by the socket's refusal. Open: whether a
pull should run on every message from the peer or on a timer.
