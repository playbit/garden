# K4: the replicator

The replicator uses the peer Channel and committed snapshot mappings to
keep eligible tree stores on two linked instances in sync. It writes
unheld stores directly. When an owner is running, its runtime applies
verified batches between turns. Private spaces are excluded.
[Peer protocol](kvts.md) · [Snapshot and writer exclusion](#2-the-reader-in-another-cell) ·
[Guest acceptance](#8-acceptance)

## 1) The model

```mermaid
flowchart LR
  subgraph A["Garden a"]
    O["owner cell: a program<br/>its store live, WRITE"] -- "APPLY batches in a Memory object#59; ACK<br/>(the sync Channel)" --- R["replicator cell<br/>a snapshot of each eligible space's block 0<br/>kvts puller and server"]
    O -. "COMMIT" .-> BEDROCK["Bedrock: the store"]
    BEDROCK -. "REVISION to snapshot holders" .-> R
    R -- "peer Channel, rounds" --> P["console port 2"]
  end
  P <-- "garden link a b" --> PB["console port 2"]
  subgraph B["Garden b"]
    PB --> RB["replicator cell"]
    RB -- "no holder: the replicator writes the store itself" --> SB["a store whose owner is not running"]
  end
```

- **Snapshots.** The replicator holds, for each committed, non-private space that is still live, a
  snapshot mapping of block 0, so that it gets `REVISION` when the space
  commits. For a store whose root 0 is a tree that block holds the
  committed meta page, whose root entry holds the tree's root hash
  (docs/snapshots.md 3), so that it knows the committed root. For a
  session it maps the whole store as a snapshot in
  one call, which is one consistent revision, opens it read-only with
  `kv_open` and attaches a `kvt`; the engine reads from that. Readers of
  the same revision can share a [reloadable frame](snapshots.md).
  Nothing the replicator reads is ever a page a program is writing.
- **Serving** is from a snapshot, always. **Pulling** lands in one of two
  places. A store no live cell holds a capability to: the replicator
  opens it with WRITE, runs the puller as K3 does, one transaction, and
  commits with the heap untouched. A store a cell holds: the replicator
  runs the puller in collect mode over the snapshot and sends the leaves
  that win to the owner's runtime, which applies them in its own
  transactions between the program's turns (section 5).
- **Rounds.** The two replicators say HELLO with their Gardens'
  identities (the store's, docs/store.md). The lower leads: it pulls the
  trees it wants, one session each, and says OVER; the other pulls what
  it wants and says OVER. The first round pulls everything; after it, a
  round starts when the leader has a change of its own or a hint from the
  other side. A `REVISION` event is a change; a change is told to the
  other side as CHANGED with the space id and the new root hash; a side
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
  RECV), INSTANCE (7, READ), and OWNER (`SYS_BOOT_OWNER`, 10) per other
  cell with the cell's index, its binary path and its end of a Channel to
  that cell (section 5), at boot and at every later root's `CELL_SPAWN`; EXITED
  (5) when such a cell ends. The replicator never exits on its own; the
  run ends by HALT or when Bedrock has nothing else, as with the gateway.
- **Finding the trees.** `INSTANCE_INSPECT` with `SYS_INSPECT_SPACES` lists every
  space with its id, size and generation, a page at a time (docs/m6.md
  6). For each that is neither private nor new nor being deleted (docs/store_plan.md 13)
  the replicator opens the space by id, which `SPACE_OPEN` with no
  owner lets it alone do, maps block 0 as a snapshot and reads
  the meta page's root entry (`kv_root_hash`): a store with the magic of
  docs/store.md whose root 0 carries the tree flag is a tree store, and
  the entry's hash is its root. Up to 64 slots join a space id and watch to the committed
  root hash, the root hash last pulled from the other side and the root
  hash used to detect a pending hint. Block 0 stays mapped for the `REVISION`
  events; a `REVISION` remaps it and reads the new root from the page,
  with no store opened. When the revision marks the store as retiring,
  the replicator closes its watch. An active session ends at the next
  request or reply boundary. A snapshot reply includes its first LEAVES
  frame. A refused ROOT already ends the peer's session.
  The list is read again at every OWNER, since a
  new cell may have a new store; an OWNER and a tree found after HELLO
  start a round when a store is wanted, since a holder is how a kept
  store pulls.
- **Who holds a store.** Before it opens a store in its turn the
  replicator asks whether a live cell other than itself holds it, and
  which: an owner (section 5), through whose runtime the pull then
  goes, or a holder without a sync Channel, for which the pull waits.
  Bedrock does not say which cells hold a space, since that is a walk of
  every cell's table; it says how many capabilities name the space's
  object (`holds`), and of a cell's table what each capability names
  (docs/m6.md 6). So the replicator joins: the spaces' records, a page
  at a time, give each store's object and its holds; its own table,
  a page of `SYS_INSPECT_CAPS` at a time, gives the capabilities of its
  own to take off, the watches and its own heap's and store's; what is
  left is held by another, in a table or on its way inside a message,
  and only then are the owners' tables asked for, a page at a time each:
  the owner of the lowest index with a capability to the object is the
  one, and when none has one the holder has no sync Channel. The look
  is once for a step of the turn, that is before each OPEN, and not
  kept across a pull, since cells start and end meanwhile: a page of
  spaces and a page of the replicator's table and the empty one that
  ends each a step while no other cell holds a store wanted, and the
  pages of every owner's table when one does. The exclusion rule (section 2)
  is Bedrock's own and is what makes the answer safe to act on: a holder
  that came after the look meets `SYS_E_BUSY`, or the replicator does.
  The join's two looks are of two moments too, so the count can come
  out wrong, and then it picks the wrong way for that step and no more:
  too low, the store is opened directly and the rule refuses the map;
  too high, the pull waits for a holder that is not there. Either way
  the pull is put off to the next change, as it is after a look that a
  holder came or went behind.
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
  OVER. Then both wait. A `REVISION` on the leader starts a round; on the
  follower it sends CHANGED, which the leader answers with a round. A
  CHANGED from the leader tells the follower what to pull in its turn.
  Hints that arrive during a round are kept for the next one. A round
  starts for a change only, never for a store a round could not pull
  (a cell holding it, a pool with no unit), which stays wanted until the
  next change; a store whose page says a tree but which does not open as
  one, or whose tree does not begin, is left alone, unwanted, until its
  page changes, and served as NONE. A side compares roots before it
  pulls, so an idle round costs two frames.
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
  The leader sends at most one CHANGED per watched tree at the start
  of its turn (64 × 56 bytes).
  The initial round already compares every tree. Later revisions during
  a round update the watched roots for the next turn. This leaves the
  leader able to read while the follower sends. The follower hints
  immediately even when idle, since an unknown store can get no reply
  and a later hint for another store must still get through.
- **The replicator's own commits** raise `REVISION` events of their own;
  it recognizes them by the root it just wrote and does not hint them
  back.

### Progress without cell exits

**Raw link design, 2026-12-14.** The preceding sections describe the
implementation. The target is to synchronize a store while its app is
running, after it quits and when it starts again. A user can free space
in an unrelated app and have a stalled pull resume on the same idle link.
No step requires a cell to exit.

#### Bind an owner to one store

The [boot binding](../cell/kv.c) applies to the default store. Holding
a grant to a second Space says nothing about where APPLY will write.
Have the trusted starter associate the actual default store it grants at
launch with a fresh APPLY Channel. Alternatively, derive the identity
from a grant delivered with an authorized binding, as in the
[selected replica](#one-selected-replica). A caller-supplied ID alone
cannot designate a writer. Test an owner that also holds a different
tree and verify the other tree's sentinel.

Keep at most one active binding per store. Refuse a second offer unless
the starter explicitly replaces the first. With a binding, collect from
a committed snapshot and wait for the owner's ACK. Observe closure even
while idle. On closure or replacement, retire the old Channel, abandon
any outstanding ACK and keep unfinished work pending. Finish the old
peer exchange at a safe frame boundary. A late reply cannot complete a
new session, even in the same cell slot. If an old reader can still
use an unacknowledged batch, isolate its Memory before sending another
batch. Exercise the full owner table alongside boot and peer traffic
without requiring a select arm per owner.

Without a binding, try the direct pull. [Bedrock](../bedrock/space.c)
checks exclusion at the writable mapping. On refusal after HAVE, end
the peer exchange, release temporary handles and wait locally. A new
binding can make a pull possible even if the grant count never changes.
With no binding, moving a conflicting grant between a queue and a cell
still excludes a direct writer. Neither transfer needs a holder scan.
The selected private store always requires its owner.

```mermaid
sequenceDiagram
    participant A as App
    participant Q as Channel
    participant B as Bedrock
    participant R as Replicator
    A->>Q: Move Space grant
    A->>B: Exit
    R->>B: Request writable mapping
    B-->>R: BUSY
    Q->>B: Release queued grant
    B-->>R: Retry may succeed
    R->>B: Request writable mapping again
    B-->>R: Granted if still available
```

#### Retry on a change that can help

| Why work stopped | What can make it progress |
|---|---|
| A conflicting grant exists | The last conflict clears, including discard of a queued grant, or an owner offers a binding. |
| Physical admission failed | The [storage allocator](persistent-memory.md#pressure-and-addresses) can admit more work, even if the released reservation belonged to another Space. |
| The owner refused a batch at its local limit | The owner signals Retry on the current binding when its budget increases. |

Keep the wanted root until success or retirement. Arm interest with the
refusal or compare a generation before sleeping. A change between the
failed attempt and sleep must be observable, even after its temporary
handle closes. Coalesce wakes, recheck on retry and cancel interest
when work ends. A wake grants no rights and reserves no capacity. The
notification interface remains open.

The leader can start another round. A follower can request one by
repeating CHANGED for a known store, even with the same root. The leader
grants a turn independently of whether it needs to pull. A fresh hint
clears cached NONE. After a transient serving failure, repeat the hint
once service can resume. A refusal alone never triggers a round. Keep
unknown hints harmless, suppress echoes of local merges and preserve
the [bounds on crossed writes](measurements/port-output.md#what-the-peer-needs-to-hold).

#### Discover committed stores

**Prefer B for the raw link.** In the [guest comparison](measurements/kvr-discovery.md)
an idle watch by itself prevented `SYS_COMMIT_UNHELD` retirement.
Short-lived snapshots let retirement proceed between reads. They cost
an extra scan on sparse changes, particularly with many private Spaces.

Enumerate committed, visible Spaces at startup. Discover publication
while the creator stays alive. Observe retirement, including removal
through an ancestor. Keep private, new and deleting Spaces out of the
raw set. Consume the pending wake before scanning, with further changes
latched, or compare a generation when sleeping. A concurrent change
behind the cursor must cause another pass. If the bounded table fills,
retry discovery when a slot frees up.

- **A. Watch individual Spaces.** Invalidate enumeration on membership
  changes. Keep block zero mapped for each eligible Space, including
  those that might become trees. Use `REVISION` for committed changes.
- **B. Watch the collection.** Coalesce visible publication, change and
  retirement. Compare IDs and committed generations on enumeration.
  Read changed roots through short-lived block-zero snapshots. Remember
  only the revision actually read. Retry a failed read. A reused record
  index cannot identify a store.

**Guest prototype.** [The isolated reader](../tests/kvrdiscovery.c)
runs in the raw replicator's slot. Run it on a fresh disk with
`./run.sh incognito=1 replicator=0 _build/tests/kvrdiscovery.bin`.
[Measurements](measurements/kvr-spaces.md) include real CQ delivery.

The reader supplies `SYS_INSPECT_ARM_SPACES` in f on the first
`SYS_INSPECT_SPACES` page (e = 0). Bedrock checks Instance READ and
the raw replicator role. The page and arm share the store lock. The
first visible birth, committed generation change or unlink consumes
the arm. One empty `SYS_EVENT_SPACES` waits for CQ room. Further
changes fold into the upcoming scan. Ordinary inspection leaves the
arm alone. No Space or revision is held by the arm.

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

The current G replicator still uses A. Before switching it, exercise
G dispatch and table exhaustion, suppress hints for a root just
merged locally and keep session snapshots consistent. Retire the raw
watch table, mask and remapping code with the switch. Keep ordinary
`REVISION` delivery and the selected store's snapshot support.

#### Retirement order

1. Prove bindings and direct admission. Delete the joins over Space
   objects and capability tables, holder subtraction and lowest-cell
   selection. Keep inspection for discovery while it has a caller.
2. In parallel, prove follower retry, discovery and the two kinds of
   capacity recovery. On [the production link](../tests/kvr.py), release
   reservations while the pressure cell lives and raise an owner's
   limit without starting `hello`. Exercise both peer roles, a saturated
   link, unchanged roots and prolonged refusal. Require quiet after
   convergence and during a persistent block.
3. With all paths working together, delete raw `EXITED` handling,
   [init's forwarding and name test](../apps/init.c) and tests waiting
   for exit log lines. Keep other [exit consumers](cells_plan.md#23-retire-global-exit-reporting)
   independent. Consider removing the AP's physical retry timer only
   after proving equivalent progress for the selected store.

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

- **The sync Channel.** Every cell init starts but the replicator gets,
  with `replicator=`, its end of a Channel to the replicator in a new
  boot info word, `sync` (0 without a replicator), moved by `CELL_SPAWN`;
  the replicator gets the other end in the OWNER message init sends.
  The first message on it, from the replicator, is SYNC_HELLO with a
  Memory object of 2 MiB, READ, which carries the batches from then on;
  the runtime keeps its read handle. On APPLY it copies the declared bytes
  into private batch Memory before processing or deferring the batch.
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
  On a raw link, the replicator's boot endpoint and messages (section 3); the `sync`
  word and the OWNER Channels (section 5); EXITED to the replicator from
  init for every other cell's end, as to the gateway. `SYS_INSPECT_REPLICATOR` (16) marks the cell in
  `cells`.
- `SPACE_MAP` with `SYS_SPACE_MAP_SNAPSHOT`, `SYS_EVENT_REVISION`,
  `SYS_E_BUSY` and the exclusion rule (section 2).
- `SYS_BOOT_PEER` (9) and `SYS_BOOT_OWNER` (10): two boot message kinds,
  the first the one K3 decision 10 did without for a plain program and
  needs now that the Channel is one of three things a system cell gets.
- No new op: the snapshot is a flag of `SPACE_MAP`, the trees are found
  with `INSTANCE_INSPECT`, the batches ride a Memory object through a Channel.

## 7) Programs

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

Run `python3 tests/kvr.py` after `gmake` for the G cell on the raw peer
port. It cuts a reply mid-transfer, reboots both stores and compares the
reported root prefixes. Once the link is idle it loads `kvrbench` on
each side in turn. Each commit must send `CHANGED` on that same link.
The first reaches an unowned store. The second goes back through the
first live owner, which must apply the entries and report the new count.
A fresh pair exercises direct and live pulls of 1,000 and 10 entries.
The relay counts bytes in both directions through the last turn.

The [burst test](../src/tests/kvr_burst.g) drives 150,000 changes at the
watch boundary on each side before reading again. Each tree is unknown
to the other side. The relay must see both final hints and complete turns.
With two production replicators and `kvrretry`, the harness splits HELLO
and sends a burst of hints before reading a snapshot reply. It then
combines requests and stops reading until both senders wait. It compares
eight snapshot replies per side byte for byte, resumes the link, and
checks both owners' rows and full root hashes after retry.

On two 256 MiB disks, `recordroom` holds write reservations until each
device refuses another grant. The direct pull and a live owner's APPLY
must both report the refusal and keep the old rows. Stopping the two
pressure cells releases the grants. EXITED starts another round on
the same link with unchanged roots. Both stores must have 3,010 rows
before their next ten local writes after reboot.
The filesystem peer and `sys.replicator` use the same `std.kvts.feed`
and `next` loop. The filesystem starts with a scratch inventory.
`std.kvts.snapshot` serves a committed view or collects leaves to hand
to an owner. Only `std.kvts.pull` requests a writable store. The watches
of `std.replica` stay pinned independently of those sessions.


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

`std.replica.bootstrap` installs both control readers when the boot
message arrives. This keeps an early Pair and its peer's HELLO in order.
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

For the production retry check, run `tests/kvrretry` as a live owner on
both ends of a `replicator=` link. When each reports its first refusal,
load `tests/hello` on the leader to trigger another round. Both owners
must recover both rows with the extra capacity.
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
   when a root changed, which answers docs/kvts.md 9's open question. (A
   timer: the runtime has no clock to wait on, and a pull of nothing
   would still walk two roots. Two interleaved sessions with a role in
   every frame.)
4. **A pull into a held store goes through the owner's runtime as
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
