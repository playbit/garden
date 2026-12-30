# K4: the replicator

The replicator uses the peer Channel and committed snapshot mappings to
keep eligible tree stores on two linked instances in sync. It writes
unheld stores directly. With an explicit binding, the owner runtime applies
verified batches between turns. Private spaces are excluded.
[Peer protocol](kvts.md) · [Snapshot and writer exclusion](#2-the-reader-in-another-cell) ·
[Guest acceptance](#8-acceptance)

## 1) The model

```mermaid
flowchart LR
  subgraph A["Garden a"]
    O["owner cell: a program<br/>its store live, WRITE"] -- "APPLY batches in a Memory object#59; ACK<br/>(the sync Channel)" --- R["replicator cell<br/>Space IDs, generations and roots<br/>kvts puller and server"]
    O -. "COMMIT" .-> BEDROCK["Bedrock: the store"]
    BEDROCK -. "SPACES on visible changes" .-> R
    R -- "peer Channel, rounds" --> P["console port 2"]
  end
  P <-- "garden link a b" --> PB["console port 2"]
  subgraph B["Garden b"]
    PB --> RB["replicator cell"]
    RB -- "unbound and Bedrock admits WRITE" --> SB["a store whose owner is not running"]
  end
```

- **Snapshots.** Raw discovery reads the hash of tree root zero from a
  short-lived snapshot of block zero. It closes the handle before
  reading another Space. A session that needs a snapshot opens the
  whole store at a consistent revision with `cell_kv_open_snapshot`
  and attaches a `kvt` for the engine to read. Readers of
  the same revision can share a [reloadable frame](snapshots.md).
  Nothing the replicator reads is ever a page a program is writing.
- **Serving** is from a snapshot, always. **Pulling** lands in one of two
  places. For a bound store the replicator collects winning leaves
  from a snapshot and sends them to the owner's runtime (section 5).
  Otherwise it requests a writable mapping. On success it pulls in one
  transaction and commits with the heap untouched. If another grant
  prevents the mapping, the store stays wanted.
- **Rounds.** The two replicators say HELLO with their Gardens'
  identities (the store's, docs/store.md). The lower leads: it pulls the
  trees it wants, one session each, and says OVER; the other pulls what
  it wants and says OVER. The first round pulls everything; after it, a
  round starts when the leader has a change of its own or a hint from the
  other side. CHANGED carries the Space ID and new root hash. A side
  pulls a tree in its turn when the root the other side named is not the
  root it has.
- **Identity.** Stores pair by space id. Init opens the same default-store id
  for a given label on each Garden (docs/kv.md 5). Those stores share
  a tree key and have two replica ids from the two Gardens’ store
  identities (docs/kvts.md decision 11).
  A space id the other side does not have is NONE and skipped: whether
  the other Garden should get a copy is the directory's question.

## 2) The reader in another cell

- **The mapping.** `SPACE_MAP`'s `e` takes
  `SYS_SPACE_MAP_SNAPSHOT`: blocks `[first, first + count)` of the space
  at their committed revision at the moment of the call, under Bedrock's
  lock, so that one call is one consistent revision of the range. The
  windows are read-only whatever the capability's rights, READ suffices,
  and a store through one is a data abort: the fault record of
  tests/readonly, not the opening of the window. Each window
  [pins a verified leaf](snapshots.md#2-the-pools-rules) at map time.
  Eviction drops the grant. A later access reloads the original bytes.
- **Pinned.** Later commits of the space do not change what the holder
  sees: the revision guarantee of docs/hypercell.md 2. When a transaction
  of the space ends, every cell with a snapshot window onto it gets
  `SYS_EVENT_REVISION` (5), endpoint 0 and no capabilities, size 16, the payload the
  handle to the space whose snapshot window it is and the generation now
  current; one event per commit per such handle, not per block, so that
  a cell holding a watch and a session on one space hears for each; a
  handle's pending event goes with the handle when it leaves the cell,
  dropped, sent on or ended with the cell, so a cell holds at most one
  pending event per live handle whatever it does with its queue, and
  cannot fill Bedrock's table. To see the new revision
  the holder
  closes the handle, which releases its windows and units, takes a new
  handle of the space, opened by its id through its owner or a clone of
  one it keeps, and maps a snapshot again. No new op: `CAP_DROP` and
  `SPACE_OPEN` or `CAP_CLONE` do it.
- **Exclusion.** A WRITE mapping by the replicator of a space any other
  live cell holds a capability to is refused with `SYS_E_BUSY` (-7); a
  `SPACE_OPEN` by any other cell of a space the replicator maps with
  WRITE is refused with it too, and `bedrock_cell_spawn` refuses a cell whose
  heap or default store the replicator so maps, which `garden load`
  reports. The replicator cannot stage whole-block discards.
  The replicator's direct pulls are short, a few ms, and a cell
  that meets BUSY tries again; the rule is what makes "no live cell holds
  it" a fact rather than a race. Two cells of one binary sharing a store
  under the single-writer convention (docs/m2.md 1) are untouched: the
  rule is about the replicator only. For a program that requests one
  writer, Bedrock counts WRITE grants to the selected store in tables and
  queued messages. It discounts the incoming WRITE on a direct start and
  the replicator’s other WRITE grants. Any remaining WRITE gives
  `SYS_E_BUSY` (docs/kv.md 5).

`cell_kv_open_snapshot` checks the generations returned when mapping block
zero and the remaining blocks. If a commit falls between those maps,
the reader gets `KV_E_BUSY`, closes the handle and retries with a fresh one.

## 3) The replicator

- **The raw-link cell.** A standalone `replicator=<cell>` names
  `sys.replicator` and claims the peer port. On an AP desktop the same
  binary uses the [selected-store bootstrap](#booting-the-packaged-pair).
  On the raw link init starts it with `SYS_CELL_REPLICATOR`. Its boot
  endpoint carries PEER
  (`SYS_BOOT_PEER`, 9: its end of the Channel to the peer port, SEND and
  RECV), INSTANCE (7, READ), then OWNER (10) with the launch store's
  snapshot grant and APPLY endpoint (section 5).
  The replicator runs until HALT or the end of its peer link.
- **Finding the trees.** [Discovery](#discover-committed-stores) tracks up
  to 64 visible Spaces, including those without a tree. Only the raw
  replicator can open by ID without an owner. It reads the tree flag
  and hash with `kv_root_hash` and keeps the last hinted and pulled
  hashes for comparison. A retired ID stops taking new requests.
  Its slot stays reserved until an active exchange ends at a request
  or reply boundary. A snapshot reply includes its first LEAVES
  frame. A refused ROOT already ends the peer's session.
- **Choosing a writer.** At HAVE, look up the store's ID in the binding
  table (section 5). Collect from a committed snapshot for its owner.
  Without a binding try the direct pull. Only a successful writable
  mapping admits it. A conflicting grant in a cell or queued in a Channel
  gives BUSY. Send ERROR to end that exchange and keep the store wanted.
- **Frames.** The peer Channel carries frames of docs/kvts.md 2's shape,
  `[size u32][type u16][flags u16]` and the payload, the engine's types 1
  to 8 inside a session and the replicator's own outside: HELLO (100: the
  Garden's identity, 16 bytes, and a version), OPEN (101: a space id),
  HAVE (102) or NONE (103), OVER (104), CHANGED (105: a space id and a
  root hash), ERROR (106). The replicator reassembles frames from the
  stream itself, in one buffer of `KVTS_FRAME_MAX`, and hands the engine
  whole frames, so that the stream's level is never in doubt: a frame of
  the engine's type outside a session, or of the replicator's inside one,
  is ERROR and ends the link's rounds (decision 8).
- **A round.** The leader, with a change of its own or a hint pending,
  for every tree whose remote root it does not have: OPEN; the other side
  maps the store's snapshot, answers HAVE and serves, or NONE; the leader
  runs the puller through the session to BYE, lands it (section 1), and
  goes on; then OVER. The follower does the same for its wants and says
  OVER. Then both wait. When the leader discovers a new local root,
  it starts a round. When the follower discovers one, it sends
  CHANGED. For a known store, even a repeat of the same root requests
  a turn and clears a cached NONE. The leader can hand over the turn
  with OVER alone if it already pulled that root.
  It ignores unknown stores. A CHANGED from the leader tells the follower
  what to pull in its turn. Hints during a round request at most one
  more round. A refused pull stays wanted until a change can help.
  Refusal alone starts no round. A store whose page says a tree but
  which does not open as one, or whose tree does not begin, is left
  alone until its page changes and served as NONE. A side compares
  roots before it pulls, so an idle round costs two frames.
  The leader alone starts rounds, so two sessions never cross on the one
  Channel (docs/kvts.md decision 4 kept).
- **Raw peer backpressure.** The sender waits for room on each Channel
  send of up to 4,000 bytes. It advances only after acceptance. A closed
  Channel ends the link. Losing the Mac socket can drop bytes in the
  bridge while the guest Channel stays open.
  KVTS permits one outstanding request. A snapshot's ROOT and first
  LEAVES can arrive together. Further chunks wait for NEXT. The leader
  must be able to accept that first reply into its port even if the
  follower is busy sending CHANGED and needs the leader to read.
  [Bedrock](../bedrock/port.c) reserves the 88-byte ROOT, one
  [maximum frame](../lib/kvts.h) and a turn of hints, rounded up to
  1,032 KiB. [Crossed writes](measurements/port-output.md#what-the-peer-needs-to-hold)
  can stall both writers with smaller buffers.
  The leader sends at most one CHANGED per tree at the start
  of its turn (64 × 56 bytes).
  The initial round already compares every tree. Later revisions during
  a round update the cached roots for the next turn. This leaves the
  leader able to read while the follower sends. The follower hints
  immediately even when idle, since an unknown store can get no reply
  and a later hint for another store must still get through.
- **Local merges.** A direct pull records the root it committed before
  consuming the wake. A pending local hint survives. For a live owner,
  wait until the pull ends to read its new root. An exact match with
  the served ROOT needs no echo, even if the peer committed again
  after CHANGED. Keep a different hint received during the pull for
  another turn. A different merged root can include local edits and
  needs a hint.

### Progress without cell exits

The raw link discovers stores, replaces owners and retries refused pulls
while apps stay alive. An unrelated worker exiting requests no turn.

#### Bind an owner to one store

The starter binds the actual store grant to the fresh Channel at
[launch](../apps/init.c). See [Owners](#5-owners) for delivery,
replacement and closure. A new binding can make a pull possible even
if the grant count never changes.
With no binding, moving a conflicting grant between a queue and a cell
still excludes a direct writer. Neither transfer needs a holder scan.
The selected private store always requires its owner.

#### Release a conflicting grant

[Writer exclusion](../bedrock/space.c) records interest under the store
lock when another hold prevents a raw WRITE mapping. The [direct
pull](../cell/inventory.c) closes its temporary handle on failure.
Consequently the last release brings the count to zero even if the
other holder closed first. A queued attachment, a bound Space and the
publisher's WRITE through thaw all count. Moving a grant preserves it.

```mermaid
sequenceDiagram
    participant R as Raw follower
    participant B as Bedrock
    participant A as Live app
    participant P as Peer leader
    R->>B: Map wanted Space for WRITE
    B-->>R: BUSY, remember interest
    R->>B: Close temporary handle
    A->>B: Drop RECV holding last queued grant
    B-->>R: SPACES
    R->>B: Rearm and inspect holds
    B-->>R: Zero holds for this ID
    R->>P: CHANGED with unchanged root
    P-->>R: OVER
    R->>P: OPEN
    R->>B: Retry WRITE with exclusion checks
```

An interest follows the volatile Space record through object recycling.
A last release invalidates the [collection](#discover-committed-stores).
Only the raw reader observing zero consumes the wait during inspection.
A grant reacquired before inspection keeps it live for the next release.
A successful WRITE map, unlink or replicator teardown cancels it.
No capability or revision is pinned.

The reader checks the count even for cached generations. It retries a
still-wanted direct refusal once, subject to the current binding. An owner
can supersede that refusal while Bedrock still owes a scan. A new conflict
after inspection is checked again at MAP and can establish a fresh wait.
See [grant measurements](measurements/kvr-grant-relief.md).

#### Retry on a change that can help

| Why work stopped | What can make it progress |
|---|---|
| A conflicting grant exists | The last conflict clears, including discard of a queued grant, or an owner offers a binding. |
| Physical admission failed | The [storage allocator](persistent-memory.md#pressure-and-addresses) can admit more work, even if the released reservation belonged to another Space. |
| The owner refused a batch at its local limit | The owner signals Retry on the current binding when its budget increases. |

After [local recovery](measurements/storage-admission.md), a checked
physical refusal returns `SYS_E_DISK_FULL` (−9). The direct engine
preserves the error through close. A raw boot owner retains its working
blocks and replies with −9 in ACK.applied, other fields zero apart from
the tag. Transaction limits, RAM exhaustion and owner quotas do not arm
a disk wait. Selected accounts keep their own retry policy.

[Bedrock](../bedrock/store.c) remembers a volatile observation on the
refused Space under the store lock. Further failures preserve that
observation until the reader sees the change, even if another use of
the same Space fails before the ACK arrives. Only the raw replicator with Instance
READ can compare it by public ID using `SYS_INSPECT_ADMISSION`. No device
counter crosses the boundary. A mismatch returns 1 for an immediate retry.
Equality returns 0 and arms one device-wide wake shared by the waiting
stores. An absent or retired observation gives `SYS_E_INVALID`. A zero ID
cancels the arm. Unlink and loss of the role invalidate observations.

```mermaid
sequenceDiagram
    participant R as Raw replicator
    participant B as Bedrock
    participant A as Live app
    R->>B: Prepare another block in X
    B-->>R: DISK_FULL, remember refusal for X
    A->>B: Discard reservations in Y
    R->>B: Close temporary writer for X
    R->>B: Compare and arm for X
    B-->>R: Y already freed capacity, retry
    Note over R,B: If Y frees capacity later, SPACES wakes R
```

Returning the direct writer's own promises leaves its observation
unchanged. Independent relief counts even during cleanup or while an
owner ACK is in flight. Returned promises and runs, growth, unused flush
debt and pages freed by flush or unpin can all help. The first such
change consumes the arm and shares the pending SPACES event, including
when the CQ is full. Recompare waiting IDs after a scan. A collection
edit alone can wake the reader without releasing disk space. Keep the
root wanted, recheck admission on retry and drop the wait on retirement,
withdrawn demand or a change of owner. No wake reserves capacity.
[Measurements](measurements/kvr-admission.md)

The leader can start another round. A follower can request one by
repeating CHANGED for a known store, even with the same root. The leader
grants a turn independently of whether it needs to pull. A fresh hint
clears cached NONE. After a transient serving failure, repeat the hint
once service can resume. A refusal alone never triggers a round. Keep
unknown hints harmless, suppress echoes of local merges and preserve
the [bounds on crossed writes](measurements/port-output.md#what-the-peer-needs-to-hold).

#### Discover committed stores

The [raw G replicator](../src/sys/replicator.g) tracks the collection.
An [idle watch](measurements/kvr-discovery.md) alone prevented
`SYS_COMMIT_UNHELD` retirement. [Production measurements](measurements/kvr-raw-discovery.md)
include the cost of rescanning after a single edit.

The reader supplies `SYS_INSPECT_ARM_SPACES` in f on the first
`SYS_INSPECT_SPACES` page (e = 0). Bedrock checks Instance READ and
the raw replicator role. The page and arm share the store lock. The
first visible birth, committed generation change, unlink or last
release after a refused WRITE consumes the arm. One empty
`SYS_EVENT_SPACES` waits for CQ room. Further changes fold into
the upcoming scan. Ordinary inspection leaves the arm alone. No Space or revision is held by the arm.

```mermaid
sequenceDiagram
    participant R as Reader
    participant B as Bedrock
    participant W as Writer
    R->>B: Inspect from zero and arm
    B-->>R: Page one includes X at generation 7
    W->>B: Publish X at generation 8
    B-->>R: SPACES when the CQ has room
    R->>B: Finish remaining pages
    R->>R: Consume SPACES
    R->>B: Inspect from zero and arm
    B-->>R: X at generation 8
    R->>B: Open X, snapshot block zero, close
```

Consume the wake before arming page zero. Inspect up to 512 records
per page, skipping private, new and deleting Spaces. Match by ID.
Indices are cursors and can be reused. For a new ID or changed
generation, open a block-zero snapshot, read the root and close.
Cache the generation from the snapshot, which can be newer than the
page. Zero is valid for a metadata-only birth. A failed read leaves
the generation pending for the next change or OWNER, or for
the end of a session that may be using the last window.

At the end of the scan, retire unseen IDs, including children unlinked
by the store walk. If the table overflowed and space just became
available, scan once more. If the retiring slot is active, retry
when the exchange ends. These retries leave the arm alone. A change
behind the cursor still earns a fresh pass from zero.

## 4) The engine's collect mode

`kvts_pull_begin_collect(p, t, root, now_ms, replica_id)`: `t` is attached
to a store opened read-only, the snapshot, and the puller takes no writer.
The walk and the decisions are K3's: a leaf from the sender is checked
against the key, looked up in the snapshot and decided by last writer
wins; a leaf that wins is not written but handed to the embedder, the
puller stopping with status `KVTS_LEAF` and the leaf in `p->leaf` (key,
clock, tombstone, value, the value inside the frame buffer); the embedder
takes it and calls `kvts_pull_resume(p)`. An empty puller in collect mode
gets the snapshot the same way, every leaf handed over, and reports the
sender's key and branch factor in `p->sender_key` and `p->sender_bf` for
the owner to adopt. `kvts_pull_finish` returns the count handed over. The
normal mode stays as it is, one transaction, for stores no cell holds.

Collect mode consumes one complete frame per call. A pause leaves the
leaf in the input buffer until `kvts_pull_resume`. Bytes past a paused
frame give `KVTS_E_STATE`.

## 5) Owners

The raw replicator trusts the writer of its boot Channel. The starter
clones SNAPSHOT from the exact default Space it passes to `CELL_SPAWN`
and creates a fresh duplex Channel. The new cell gets one endpoint
as `sync`, with SEND and RECV. After a successful start, the starter
moves the snapshot and the other SEND + RECV endpoint in one OWNER.
A check or refusal publishes neither grant.
The local Clipboard and vault stay outside this path.

```mermaid
sequenceDiagram
    participant S as Starter
    participant A as App
    participant R as Raw replicator
    participant B as Bedrock
    S->>A: Default store A and sync endpoint
    S->>R: OWNER with A snapshot and paired endpoint
    R->>B: Map committed block zero
    B-->>R: Space ID for A
    R->>R: Release snapshot grant
    R->>A: HELLO with read-only batch Memory, then APPLY for A
    A-->>R: ACK with KV_E_FULL
    Note over A: Increase local capacity
    A-->>R: Retry on the same binding
    R->>R: Leader schedules a round or follower repeats CHANGED
    Note over A: Also holds unrelated tree B
    R->>B: Request WRITE for unbound B
    B-->>R: BUSY while held
```

- **One binding per store.** `std.replica.identify` consumes the grant,
  checks the Space is public, born and not deleting, and takes the ID
  from the snapshot report. A cell index is for diagnostics only.
  Reject a duplicate unless the starter sets `SYS_BOOT_OWNER_REPLACE`
  for a labelled replacement or recovery. A full table refuses another
  store by dropping the offered endpoint.
- **Replies.** Each of up to 64 owners has one duplex Channel and a
  G coroutine reading `Sync`. The reader hands one message or EOF,
  with slot and binding serial, to the main loop on an unbuffered
  Channel before reading again. Boot, peer, Space changes and that
  handoff bring the [total to 68](measurements/kvr-owner-replies.md).
  Yield after a Space change and take waiting replies before another
  scan so a stream of commits cannot starve a reader.
- **Closure.** EOF or a malformed reply retires the binding. Drop
  its task, writer and Memory. Discard remaining winners and drain
  the interrupted exchange to its normal boundary. The root stays
  wanted. Before admitting a replacement, yield so the cancelled
  reader can release its header even at full occupancy. Discard any
  reply whose serial no longer matches the slot. For a wanted store,
  closure, replacement and admission request a turn just like Retry.
  A replacement issues one request for the change of owner.
- **Retry.** After an ACK reports `KV_E_FULL` or a quota refusal, the
  raw owner can signal increased capacity with `SYNC_RETRY` on the
  same endpoint, all other fields zero. Consume the refusal once.
  If the store still needs a pull, the leader requests another round
  or the follower repeats CHANGED even for an unchanged root. Retry
  never acknowledges APPLY. Success and retirement clear the refusal.
  Physical admission failure (`SYS_E_DISK_FULL`) is separate.
- **Batch lifetime.** At first use each binding gets its own 2 MiB Memory
  object. SYNC_HELLO gives the runtime READ. The replicator reuses the
  bytes only after ACK on that binding. At most 128 MiB belongs to live
  bindings. An old READ grant can keep its earlier object alive separately.
  On APPLY the runtime copies the declared bytes into private batch
  Memory before processing or deferring.
- **APPLY.** A batch is in the object: `count` entries, each `u32
  key_len, u32 entry_len`, the key and the leaf's entry bytes as they are
  in a tree (docs/kvt.md 2), 8-aligned. The message, cell/sync.h's
  `struct sync_message`, says the batch's `bytes` and `count`; one APPLY
  is outstanding at a time, answered by ACK with `applied` and
  `generation`. A leaf of `KVT_VALUE_MAX` fits a batch alone; smaller
  leaves fill a batch together. The replicator sends the batches of a
  pull as the puller hands leaves over, and considers the tree at the
  remote root once every batch has a successful ACK. A refusal keeps the
  store wanted for the next round.
- **The runtime applies.** `cell_event_next` and `cell_event_wait` look at
  the oldest event before the program does. A message on the sync endpoint
  is the runtime's. The boot Channel selects the default store, opened at
  the first APPLY if needed. For a selected store, `cell_sync_bind` takes
  an open writable KV and returns the peer endpoint of a fresh Channel.
  Another writable KV view of the Space prevents binding. While bound,
  another writable view cannot open. Read-only snapshots can still open.
  The Channel's buffered slot holds the outstanding ACK even when the owner has
  used every pending send and the peer has yet to grant receive credit.
  The boot binding lives until cell exit. APPLY uses root 0 of the bound KV,
  checks every entry with `kvt_leaf_check` against the tree's key, begins
  a merge transaction at the batch's highest clock (`kvt_begin_merge`),
  and for every entry reads the local leaf and writes the remote one when
  it wins by clock, then by leaf hash, with `kvt_put_clocked`; commits the
  transaction; commits the store's space alone with `cell_commit`, without
  SYNC; answers ACK; and then hands the event to the program as it is, a
  message on `cell_sync_endpoint()` with the batch's words, so that a
  program showing its store may refresh. A program that passes over
  endpoints it does not know, as tests/kvsync's loop does, loses nothing.
- **A writer open.** When the program holds the store's writer, the merge
  cannot begin (`KV_E_BUSY`); the runtime keeps the APPLY's two words as
  the one pending batch, releases the event, and retries at the next
  `cell_event_next` or `cell_event_wait` with that KV's writer closed, with no
  notice to the program. The object's content stands until the ACK,
  and the replicator sends nothing before it. Closing an explicit binding drops
  its endpoint and batch Memory and cancels the pending APPLY. Closing
  the bound KV also closes the binding, except for the default KV. Its boot
  handle stays live. Use `cell_sync_close` to detach an explicit default binding.
  An invalid message shape or sequence closes the Channel and releases its grants.
- **The store alone.** The runtime's commit is of the store's space only.
  A program whose heap mirrors its store already lives with the store
  changing under it, since that is what sync is; one that commits heap
  and store together still does, and finds the sync's revisions in the
  store's history as it finds its own.

## 6) In Bedrock and the tools

- `replicator=<cell>`: as `gateway=`, read by init; `run.sh` adds
  `vzrun`'s peer socket for it as it does for `peer=`, and `garden boot`
  adds it always.
  Section 3 describes the raw boot endpoint and section 5 the `sync`
  word and OWNER Channels. `SYS_INSPECT_REPLICATOR` (16) marks the cell in
  `cells`.
- `SYS_INSPECT_ARM_SPACES` on the first Space page and
  `SYS_INSPECT_ADMISSION` share `SYS_EVENT_SPACES`
  for [raw progress](#progress-without-cell-exits).
- `SPACE_MAP` with `SYS_SPACE_MAP_SNAPSHOT`, `SYS_EVENT_REVISION`,
  `SYS_E_BUSY` and the exclusion rule (section 2).
- `SYS_BOOT_PEER` (9) and `SYS_BOOT_OWNER` (10): two boot message kinds,
  the first the one K3 decision 10 did without for a plain program and
  needs now that the Channel is one of three things a system cell gets.
- No new op: the snapshot is a flag of `SPACE_MAP`, the trees are found
  with `INSTANCE_INSPECT`, the batches ride a Memory object through a Channel.

## 7) Programs

- **`tests/kvrbinding`** runs the raw G replicator with a local peer,
  fills the owner table, checks idle closure and a malformed reply,
  holds a refusal through an unrelated Retry, then checks the
  follower requests another turn on closure and replacement during
  APPLY. It also checks stale replies, retained bytes and an unrelated
  held tree.
  Run after `gmake` and look for `unrelated tree passed` and exit 0.

  ```sh
  ./run.sh incognito=1 first=2 _build/apps/replicator.g.bin \
    _build/tests/kvrbinding.bin _build/tests/kvrbinding.bin
  ```

- **`tests/revision`** and **`tests/revreader`**, two cells: the writer
  sends a READ clone of a store of its own over the boot Channel, then
  writes a record and commits, ten times, waiting for the reader's word
  between; the reader maps a clone of it as a snapshot, reads the
  committed record and never a torn one, gets `REVISION` after each
  commit, remaps and reads the next; after the tenth it writes through
  its snapshot window and ends with a fault record, the run with it.
- **`lib/test/kvts_test.c`**: a pull in collect mode whose leaves, applied
  to a copy of the puller's tree by the owner's rule, give the root hash
  of a normal pull; an empty puller in collect mode gets every leaf and
  the key.
- **`sys.replicator`**: section 3.
- **`tests/journal`**: writes one entry, `<identity>-<boot>`, into its
  default store's tree, making it one if it is none, commits heap and
  store, and prints every entry in key order. Without a sync Channel it
  exits; with one it stays, printing the entries again at every sync
  notice, until `garden stop`.
- **`garden boot ... replicator=<cell>`**, `garden link`.

## 8) Acceptance

Run `python3 tests/kvr_repeat.py` for the [quiet link](measurements/kvr-progress.md).
One raw leader clears NONE, ignores an unknown store, grants a repeated
root a turn without OPEN, and coalesces 1,000 more requests behind OVER.

Run `python3 tests/kvr.py` after `gmake full` for the G cell on the raw peer
port. It cuts a reply mid-transfer, reboots both stores and compares the
reported root prefixes. Once the link is idle it loads `kvrbench` on
each side in turn. Each commit must send `CHANGED` on that same link.
The first reaches an unowned store. The second goes back through the
first live owner, which must apply the entries and report the new count.
Another run holds OPEN until the leader commits a second time. The
follower must apply both changes without echoing the served root.
A fresh pair exercises direct and live pulls of 1,000 and 10 entries.
The relay counts bytes in both directions through the last turn.

The [burst test](../src/tests/kvr_burst.g) drives 150,000 changes at the
hint boundary on each side before reading again. Each tree is unknown
to the other side. The relay must see both final hints and complete turns.
With two production replicators and `kvrretry`, the harness splits HELLO
and sends a burst of hints before reading a snapshot reply. It then
combines requests and stops reading until both senders wait. It compares
eight snapshot replies per side byte for byte. Replay one snapshot each
way to force both owners to refuse. Each raises its own capacity and
sends Retry. Hold back the follower's repeated CHANGED until the leader
independently sends OPEN. Resume the link and check both owners' rows,
full root hashes and silence after convergence.

On two 256 MiB disks, `recordroom` holds write reservations until each
device refuses another grant. The direct pull and a live owner's APPLY
must both report the refusal and keep the old rows. The follower's app
discards its reservations first and stays alive. Its unchanged hint must
earn a turn from the still-full leader. Release the leader's reservations
in the same way. Both stores must have 3,010 rows before their next ten
local writes after reboot. [Repeated hints](../tests/kvr_repeat.py) also
checks for silence across unrelated worker exits.

The filesystem peer and `sys.replicator` use the same `std.kvts.feed`
and `next` loop. The filesystem starts with a scratch inventory.
`std.kvts.snapshot` serves a committed view or collects leaves to hand
to an owner. Only `std.kvts.pull` requests a writable store. The selected
account keeps its own block-zero watch independent of those sessions.

Run the [local peer](../tests/kvrcatalog.c) with
`./run.sh incognito=1 first=1 _build/apps/replicator.g.bin _build/tests/kvrcatalog.bin`
for idle holds, private churn, sparse hints, metadata-only birth,
ancestor removal and overflow recovery during OPEN. Run
`./run.sh incognito=1 replicator=0 _build/tests/kvrdiscovery.bin`
for [full queues, record reuse and publication behind a page](measurements/kvr-spaces.md).

1. `./run.sh _build/tests/revision.bin _build/tests/revreader.bin`: ten
   committed records read through snapshots, ten `REVISION` events, no
   torn read, a fault record at the end.
2. `_build/kvtstest` passes with the collect mode's checks.
3. Two Gardens, `garden boot -n a gateway=0 replicator=1
   _build/apps/gateway.g.bin _build/apps/replicator.g.bin
   _build/tests/journal.bin`, the same as `b`, `garden link a b`: both
   journals exit at once, each with its own entry; the replicators sync
   the two stores while no journal runs; `garden load` of the journal on
   each prints both entries. The direct path.
4. The same with journals that stay: each journal prints the other's
   entry on a sync notice without exiting, and a journal loaded on `a`
   while `b`'s runs converges the same. The owner path, both ways.
5. `tests/kvsync` with `peer=`, and every app of K1 to K3, unchanged; the
   gateway and `garden` as before.
6. docs/measurements/ has: a snapshot mapping of 1 and 32 blocks; the
   time from a commit to the holder's `REVISION`; a direct pull and an
   owner pull of 10 and 1,000 entries, in frames, bytes, round trips and
   time; the time from a journal's commit on `a` to the notice on `b`;
   an idle round's frames.
7. Tiger style: every table in Bedrock, `cell/` and `lib/kvts.c` fixed, every
   loop bounded, no recursion; nothing a peer or a program sends can
   fault the replicator or another program's runtime.

## 9) Replication limits

Each round pairs matching tree stores on two peers. Discovery of a tree
present only on one side, raw-space leases, pushed deltas, journaled
pulls and multi-peer scheduling remain open. If a link drops with an
unsent hint, the peer can wait until the next change.

### One selected replica

The [same-account protocol](sharing.md#account-sync-for-one-selected-store)
uses the KVR handoff below to bind a conversation to one local grant. The owner
supplies a committed, cell-created `PRIVATE` child containing only the selected KVT at root 0.
This gives the owner a whole replica it can retire. The existing general
scan skips it and Bedrock refuses id-only opens of private spaces.

The owner keeps WRITE. A Space holder with READ and DUPLICATE can
substitute SNAPSHOT for READ on `CAP_CLONE`. SNAPSHOT is the clone's
only access right, with delegation rights limited to those of the source.
The owner creates SNAPSHOT | DUPLICATE | TRANSFER and moves it on the selection Channel with the delivered rights
SNAPSHOT | DUPLICATE. KVR can clone a watch and a session handle. Neither
can acquire READ or WRITE by cloning, opening a child or sending a handle.
The existing map check requires a snapshot on every such handle. Test
that both clones see the last commit while the owner has an uncommitted
edit, that a live map returns `SYS_E_RIGHTS`, and that aborting the edit
leaves the exported root intact. [Space rights](../cell/sys.h) ·
[Clone rules](../bedrock/cell.c) · [Space maps](../bedrock/space.c) ·
[Local retirement contract](store.md#object-0-the-records)

```mermaid
sequenceDiagram
    participant A as Garden AP
    participant R as sys.replicator
    participant O as Owner
    A->>R: Pair 8, account B, peer mailbox
    O->>R: Select B, logical ID, snapshot grant, apply mailbox
    R->>A: HELLO v2, OPEN logical ID
    A->>R: HAVE and KVTS replies
    R->>O: APPLY batch
    A->>R: End 8, Pair 9 for B
    Note over R,O: The owner still holds the previous batch
    O->>R: ACK
    R->>O: Next batch can reuse the bytes
```

The replicator takes an owned `rchan std.replica.Boot` and calls
`std.replica.adapt input` before its first receive. The adapter decodes
the native handoff and installs native control framing on the selection
and pair readers it carries. This keeps an early Pair and its peer's
HELLO in order.
The G cell keeps one reader per binding and per pair. Closing the pair
cancels its snapshot walk and releases its watch. Closing the binding
also drops its batch Memory. An endpoint waiting for a later account
generation can stay open until its own Select arrives.

Bind the local account generation, logical store ID, snapshot grant and
owner apply Channel together. In this mode route outgoing hints and both
sides of `OPEN` through that binding. Answer an unselected `OPEN` with
`NONE` before looking up a space. Neither a wire ID nor a matching tree
fingerprint grants access. Each owner initializes even an empty replica
with `kvt_init` at root 0 and `KVT_BRANCH_FACTOR`. Use the hash-key
output of `cell_space_tree_key(logicalID, …)`. For the diagnostic KVT
replica ID draw a fresh nonzero 64-bit value at replica creation and
persist it in the tree metadata. A re-open keeps it. Bundle installs can
share a disk identity. The account round uses the two admitted AP peer
IDs for election. A tree with incompatible hash key or branch factor
refuses the session. [Tree metadata](kvt.md#the-meta-entry)

Use the existing block-0 revision watch, consistent session snapshots,
KVTS server and collect-mode puller on clones of the grant. Give this
selection its own batch Memory object, visible only to its live owner and
the replicator. Keep one batch outstanding on the bound Channel.
The owner runtime validates leaves, rechecks each winner against the
current tree, and commits the bound store handle. A busy batch waits
until the writer yields. A failed batch or owner exit leaves catch-up
pending. Report a quota refusal at the end of the round. When local capacity
increases, the owner sends Retry for the selected generation. A retry repeats
the current CHANGED hint on either side so the peer can clear a cached NONE,
even if the root stayed the same. The leader schedules the round. For physical storage pressure outside the compartment budget,
the replicator requests a retry from the AP on that pair’s local Channel
(one byte, value 1, echoed after two seconds). The AP drops the timer when
the pair ends. The side that encountered a temporary failure retries its own
work. A serving failure repeats a hint. A pulling failure also requests a
new pull. A peer's NONE alone schedules neither. A failed revision-watch
remap schedules a hint after relief. Before sending a retry hint, the
replicator remaps the watch and reads the committed root. If the requester cannot open its
local snapshot after HAVE, it ends that KVTS session with ERROR (reason 0)
before its first PULL. The server releases the snapshot and keeps the pair
open. No local timer message goes to the relay. Drop the binding
when the owner exits and resume after a new grant. The direct writer
already handles unheld stores on the explicit
link in one transaction. The account path has only a snapshot grant and waits
for its owner. [Runtime apply](../cell/kv.c) · [KVR scheduling](../src/sys/replicator.g)

**Guest acceptance.** Boot `tests/kvrowner` alone on a fresh store for
clone, transfer, child-open, live-map refusal, the busy writer, and owner
retry. Run the fixture peer alongside the ordinary production KVR cell:

```sh
./run.sh incognito=1 _build/tests/kvrowner.bin _build/apps/replicator.g.bin
```

They pull in both directions across a reconnect with an outstanding owner
ACK. The fixture compares committed roots and checks the second tree's
sentinel after attempting to open its actual Space ID on the pair.

[Batch contract](../cell/sync.h)

#### Local selection and AP handoff

```mermaid
flowchart LR
    Owner -->|Select generation, logical ID, snapshot grant, APPLY Channel| KVR
    AP -->|Pair generation, account generation, peer IDs, data endpoint| KVR
    KVR -->|clone watch and session| Snapshot[Committed private Space]
    KVR -->|verified leaves via APPLY| Owner
    AP -->|End generation| KVR
```

The ordinary KVR cell receives one empty bootstrap message from init with
two RECV Channel ends, selection first and AP control second. The owner
and AP each keep SEND on their respective Channel. All integers below are
little endian. IDs are opaque 16-byte strings in AP byte order. Each
control message begins with a 16-byte header: kind u32, reserved u32
(zero), generation u64 (nonzero). Pair generations strictly increase on
the control Channel. The owner can rebind the same logical store within
one account generation. KVR discards earlier generations.

| Channel | Message | Bytes after header | Moved capabilities, in order |
|---|---|---|---|
| Selection | Select (1) | logical store ID | private Space SNAPSHOT + DUPLICATE, owner APPLY endpoint SEND + RECV |
| AP control | Pair (2) | local account generation u64, local peer ID, remote peer ID | new data endpoint SEND + RECV |
| AP control | End (3) | none | none |
| Selection | Retry (4) | none | none |

The 56-byte Pair has its pair generation at byte 8, its nonzero local
account generation at byte 16, and peer IDs at bytes 24 and 40. KVR
requires the account generation to equal Select before mapping the watch,
sending HELLO or starting either pull. A Pair for a later account waits
for its Select. KVR drops a Pair for an older account without sending a
frame. End names the pair generation it retires. An accepted replacement
Pair retires its predecessor.

Both data ends need SEND + RECV. Create the end to be moved with TRANSFER
and attenuate on delivery. Local selection and Pair may arrive in either
order. Replacing a selection retires any Pair bound to it. Closing the
owner's APPLY Channel withdraws the selection.

AP can stop taking local frames while it waits for a relay receipt.
The paired replicator sends at most one CHANGED before the peer's first
OVER and one between successive peer OVERs. A revision or Retry after
that hint leaves one repeat pending. On the next peer OVER, send the
latest watched root, even if a Retry repeats the same root. End discards
this state. Either side can send the first hint while idle. The leader
starts a round for a local change or a received hint, so both sides get
another turn without a timer. This keeps a burst of commits from filling
the 16 data slots needed for protocol replies.

```mermaid
sequenceDiagram
    participant O as Owner
    participant R as sys.replicator
    participant A as Garden AP
    O->>R: Commit root A
    R->>A: CHANGED A
    O->>R: Commit roots B through Z
    Note over R: Keep latest root Z
    A->>R: Peer OVER
    R->>A: CHANGED Z
```

One data message carries exactly one complete KVR or KVTS frame. For 8
through 4,000 bytes the message is the frame itself, with no attachment.
For 4,001 through 1,050,118 bytes (`KVTS_FRAME_MAX`) the payload is just
the frame length u32; move one READ Memory containing the complete frame
at offset zero. The receiver copies that many bytes before parsing and
drops the Memory. Both forms include the usual eight-byte frame header
and its size must match. Paired HELLO is type 100, flags zero, sender AP
peer ID followed by version 2 u16. Raw-link HELLO uses version 1.

Fixture bytes for pair generation 7 and local account generation
`0x0102030405060708`. The new endpoint accompanies Pair.

```text
Pair  02000000 00000000 0700000000000000 0807060504030201 000102030405060708090a0b0c0d0e0f 101112131415161718191a1b1c1d1e1f
HELLO 1a000000 6400 0000 000102030405060708090a0b0c0d0e0f 0200
End   03000000 00000000 0700000000000000
```

#### Booting the packaged pair

A desktop root with `gardenap=` and `replicator=` starts KVR as an
ordinary cell. Init gives UDP to QUIC and grants the AP client its blobs from the image catalog. KVR's
boot message carries only the two RECV ends described above. In the packaged
root, init gives the vault both owner SEND ends. Once signed in, the vault
selects its account tree and tells AP its generation and logical store ID.

```mermaid
flowchart LR
    Image[Initramfs] -->|Trust anchor| AP
    UDP --> QUIC --> AP
    Owner[Vault or fixture owner] -->|Select with snapshot and APPLY| KVR
    Owner -->|Account generation and logical ID| AP
    AP -->|Pair with data endpoint, End| KVR
    KVR -->|APPLY to selected child| Owner
```

For the joint check, stage the packaged roles with the additional
`storeowner=` fixture. Init gives the fixture both SEND ends in one empty
bootstrap message, first for KVR selection and then for AP admission. The
fixture creates its own private child on each disk. The raw-link
`replicator=` keeps its peer port, INSTANCE inspection and general OWNER
fanout. These grants are exclusive to the raw topology.

QUIC stays in slot 2 and AP in 6. Init places every AP-only role,
including the vault and any filesystem roles, before placing the
replicator and optional fixture owner in the lowest free slots. Stage
refuses a line exceeding the eleven boot binaries. Stored AP-only and
raw-link manifests retain their bytes, hashes and role slots.

When upgrading an older AP root, stage the new init and Bedrock with the old
role line, then activate it. From that good root, stage and activate the
line with `replicator=` added. The packager runs both activations.
[Boot wiring](../apps/init.c) · [Packaged root](../host/macos/package.sh) ·
[Stored root contract](store.md#the-boot-space)

**Joint durability check.** Build the [AP test peer](../ap/guest.md#run-two-gardens)
and export `GARDEN_AP_FIXTURE` as in its recipe. On the Mac, run:

```sh
host/macos/package.sh
OPENSSL="$(brew --prefix openssl@3)/bin/openssl" python3 tools/sharing/test-account-store.py --host "$(ipconfig getifaddr en0)"
```

The test copies the starter disk twice and gives each owner a distinct
row. It holds owner APPLY during Source Add, then verifies that both
original AP peer IDs exchange store frames and both owners flush the
two rows. After B withdraws its selection, the test waits for A's KVR to
retire the endpoint before rebooting B. A must keep its peer ID, B must get a fresh
one, and both pulls must finish again with zero changes. With the relay
shut down, both disks must reopen equal KVT roots and rows before sign-in.
This harness and the two-Garden AP test reuse the same two NICs per
checkout and hold the same lock while their guests run. A boot refusal
before the CLI starts `open` releases the fixture NIC for a retry.
After an interrupted run, both check the previous VM's PID and instance
path before reusing its address. If boot was interrupted before the VM
published its PID, the harness prints its `.nic-boot` file. After confirming
that launch has ended and the instance is stopped, removing that file
releases the reservation.

## 10) Decisions

What else was considered is in parentheses.

1. **A snapshot mapping, pinned, and a `REVISION` event.** It is the
   revision guarantee of docs/hypercell.md 2 made an op's flag: a cell
   reads another's store at a revision that holds still, and hears when
   there is a newer one. (A reader table in the store, LMDB's lock file:
   volatile state in persistent memory, docs/kv.md decision 8. Reading
   the owner's live pages: a meta page mid-write.)
2. **The replicator is a system cell given everything at boot**, as the
   gateway and the compositor are. (Sync as a library in every program,
   K3's shape: it stops when the program stops, and every program repeats
   the loop.)
3. **Rounds led by the lower identity, hints as triggers.** One session
   at a time on the Channel stays true with no role tags, and a pull runs
   when a root changed, which answers docs/kvts.md 9's open question.
   (Polling peers on a timer would still walk two unchanged roots.
   Two interleaved sessions with a role in
   every frame.)
4. **A pull into a bound store goes through the owner's runtime as
   batches in a Memory object.** The owner stays the one writer of its
   store, as kvdb's sync feeds its one writer, and a leaf of any size
   crosses without copies through messages. (A fork of the store flipped
   under the owner: needs a diff across two stores and an owner known to
   be quiescent. The owner's runtime running the puller itself: it would
   hold the writer across many of the program's turns and carry 2 MiB of
   frame buffers in every cell. Direct writes by the replicator into a
   held store: two writers.)
5. **The runtime commits the store alone after a batch and passes the
   notice on.** The entries are durable without the program's help, the
   replicator sees them in its snapshot and does not pull them again, and
   a program showing its store hears that it changed. (Waiting for the
   program's commit: entries not durable, and a replicator re-pulling
   what it already applied. Swallowing the notice: a program would have
   to poll.)
6. **Exclusion by capability, with `SYS_E_BUSY`.** The replicator maps a
   store with WRITE only while no other cell can, and no cell gets a
   capability to it meanwhile, so "no holder" is a fact Bedrock keeps.
   (The lease: the right shape eventually, docs/concurrency.md 9, and more
   than this needs. Abort on a late holder: a race the holder's first
   write could win.)
7. **Stores pair by space id; a store one side alone has is skipped.**
   Init opens the same default-store id for a given label on both instances.
   (Creating a space with a given id on the other side: the directory's question,
   and Bedrock makes ids, docs/m2.md 1.)
8. **The replicator reassembles frames and hands the engine whole
   ones.** One framing, one parser, and the stream's level is never in
   doubt. (The engine returning the bytes after the frame that ended a
   session.)
9. **The collect mode hands leaves over one at a time** and the owner's
   batches are each a transaction, so a dropped link leaves a held store
   at some prefix of the pull, every entry of which a later pull would
   write the same; the direct path stays K3's one transaction. (Collecting
   a whole pull before applying: a buffer the size of a tree to bound.)
