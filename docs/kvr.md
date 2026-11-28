# K4: the replicator

Status: built, every acceptance criterion of section 8 met. It takes the
replicator cell from docs/kvts.md 8's "later" list and the reader in
another cell from docs/kv.md decision 8, and settles the open question
of docs/kvts.md 9 on when a pull runs. The
normative design is docs/concurrency.md 5.1 (persistent objects converge
by sync, execution is not replicated) and docs/hypercell.md 2 (an object
a cell has mapped changes revision only between the cell's turns, and
only with a message saying so). Section 10 lists the decisions.

## Goal

Without a replicator, sync is a program's own business: tests/kvsync
carries the loop, and a Garden syncs a store only while that program runs
and only if it was written to. K4 makes sync a property of a Garden. One
system cell, the **replicator**, holds the peer Channel and keeps every
tree store in the Garden in step with the peer's, whether the store's
owner is running or not, so that a program writes its store as it always
did and finds the other Garden's entries in it, while it runs or at its
next boot.

## Scope

- **A reader in another cell** (decision 1): `SPACE_MAP` with
  `SYS_SPACE_MAP_SNAPSHOT` maps blocks at their committed revision,
  read-only and pinned; `SYS_EVENT_REVISION` tells the holder when the
  space has committed a newer one. This is the mapping docs/kv.md
  decision 8 asked for, and the inspector's way into a running program's
  store later.
- **The replicator is a system cell** (decision 2): `replicator=<cell>`
  has init (docs/source.md 8) give it the peer Channel, the System with
  READ, and a Channel to every other cell, as `gateway=` has init give
  the gateway its things.
- **Rounds over the peer Channel** (decision 3): the lower identity leads;
  a round is each side pulling the trees it wants, one kvts session at a
  time; hints say what changed, so a pull runs when something did.
- **Two ways to land a pull** (decision 4): straight into a store no live
  cell holds, as one transaction; through the owner's runtime as batches
  in a Memory object when a cell holds it. `lib/kvts.c` gains a collect
  mode for the second.
- **The owner's runtime applies between the program's turns**, commits
  the store, and passes the notice on to the program (decision 5).
- **Exclusion by capability** (decision 6): the replicator's WRITE mapping
  of a space and any other cell's capability to it exclude each other,
  with a new error, `SYS_E_BUSY`.
- **Out:** the directory (a tree one side alone has is skipped, decision
  7); the lease for raw spaces and raw spaces' sync; pushed deltas (a hint
  names a root, it carries no entries); journaled pulls; several peers;
  authentication; roots other than 0; the Pi's transport; a replicator
  without a peer port (`sv` refuses the option).

## 1) The model

```mermaid
flowchart LR
  subgraph A["Garden a"]
    O["owner cell: a program<br/>its store live, WRITE"] -- "APPLY batches in a Memory object#59; ACK<br/>(the sync Channel)" --- R["replicator cell<br/>a snapshot of each eligible space's block 0<br/>kvts puller and server"]
    O -. "COMMIT" .-> SV["sv: the store"]
    SV -. "REVISION to snapshot holders" .-> R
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
  `kv_open` and attaches a `kvt`; the engine reads from that. A snapshot
  maps the block's unit in the pool, or its shadow (docs/snapshots.md
  2), and reads the drive only for a block no one has loaded. Nothing
  the replicator reads is ever a page a program is writing.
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
- **Identity.** Stores pair by space id: the default store of one binary
  has the same id in every Garden (docs/kv.md 5), so the same program's
  store on two Gardens is one tree, under the same key by derivation and
  two replica ids by the stores' identities (docs/kvts.md decision 11).
  A space id the other side does not have is NONE and skipped: whether
  the other Garden should get a copy is the directory's question.

## 2) The reader in another cell

- **The mapping.** `SPACE_MAP`'s `e` takes
  `SYS_SPACE_MAP_SNAPSHOT`: blocks `[first, first + count)` of the space
  at their committed revision at the moment of the call, under `sv`'s
  lock, so that one call is one consistent revision of the range. The
  windows are read-only whatever the capability's rights, READ suffices,
  and a store through one is a data abort: the fault record of
  tests/readonly, not the opening of the window. Each block's window maps
  the block's unit in the pool while nothing can write it, else its
  shadow, the committed content, which is never written and never dirty
  (docs/snapshots.md 2); the drive is read once for a block no one has
  loaded. The cost is a memslot per block, a copy of 2 MiB when the
  owner is writing, and a unit of the pool only for an old revision the
  holder still reads after a commit, or after the discard of what a
  cell that ended left uncommitted (docs/snapshots.md 2).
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
  cannot fill `sv`'s table. To see the new revision
  the holder
  closes the handle, which releases its windows and units, takes a new
  handle of the space, opened by its id through its owner or a clone of
  one it keeps, and maps a snapshot again. No new op: `CAP_DROP` and
  `SPACE_OPEN` or `CAP_CLONE` do it.
- **Exclusion.** A WRITE mapping by the replicator of a space any other
  live cell holds a capability to is refused with `SYS_E_BUSY` (-7); a
  `SPACE_OPEN` by any other cell of a space the replicator maps with
  WRITE is refused with it too, and `sv_cell_start` refuses a cell whose
  heap or default store the replicator so maps, which `garden load`
  reports. The replicator cannot stage whole-block discards.
  The replicator's direct pulls are short, a few ms, and a cell
  that meets BUSY tries again; the rule is what makes "no live cell holds
  it" a fact rather than a race. Two cells of one binary sharing a store
  under the single-writer convention (docs/m2.md 1) are untouched: the
  rule is about the replicator only. The one writer of a program's store
  (docs/kv.md 5) is the other way round: a start it refuses counts every
  live cell's capability with WRITE but the replicator's, which this
  rule governs, so that a watch does not keep the program from
  starting.

## 3) The replicator

- **The cell.** `apps/replicator`, named by `replicator=<cell>`, which
  implies the peer port as `peer=` does and cannot be combined with it,
  with `compositor=` or with `gateway=`. Init starts it first, with
`SYS_CELL_REPLICATOR`, and its boot endpoint carries PEER
  (`SYS_BOOT_PEER`, 9: its end of the Channel to the peer port, SEND and
  RECV), SYSTEM (7, READ), and OWNER (`SYS_BOOT_OWNER`, 10) per other
  cell with the cell's index, its binary path and its end of a Channel to
  that cell (section 5), at boot and at every later `CELL_START`; EXITED
  (5) when such a cell ends. The replicator never exits on its own; the
  run ends by HALT or when `sv` has nothing else, as with the gateway.
- **Finding the trees.** `INSPECT` with `SYS_INSPECT_SPACES` lists every
  space with its id, size and generation, a page at a time (docs/m6.md
  6). For each that is neither private nor new nor being deleted (docs/store_plan.md 13)
  the replicator opens the space by id, which `SPACE_OPEN` with no
  owner lets it alone do, maps block 0 as a snapshot and reads
  the meta page's root entry (`kv_root_hash`): a store with the magic of
  docs/store.md whose root 0 carries the tree flag is a tree store, and
  the entry's hash is its root. The table is `KVR_STORES_MAX` (64)
  entries of space id, the watch's handle and address, the committed
  root hash, the root hash last pulled from the other side and the root
  hash last hinted to it. Block 0 stays mapped for the `REVISION`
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
  `sv` does not say which cells hold a space, since that is a walk of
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
  is `sv`'s own and is what makes the answer safe to act on: a holder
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
- **The replicator's own commits** raise `REVISION` events of their own;
  it recognizes them by the root it just wrote and does not hint them
  back.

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

## 5) Owners

- **The sync Channel.** Every cell init starts but the replicator gets,
  with `replicator=`, its end of a Channel to the replicator in a new
  boot info word, `sync` (0 without a replicator), moved by `CELL_START`;
  the replicator gets the other end in the OWNER message init sends.
  The first message on it, from the replicator, is SYNC_HELLO with a
  Memory object of 2 MiB, READ, which carries the batches from then on;
  the runtime maps it when the HELLO arrives.
- **APPLY.** A batch is in the object: `count` entries, each `u32
  key_len, u32 entry_len`, the key and the leaf's entry bytes as they are
  in a tree (docs/kvt.md 2), 8-aligned. The message, cell/sync.h's
  `struct sync_message`, says the batch's `bytes` and `count`; one APPLY
  is outstanding at a time, answered by ACK with `applied` and
  `generation`. A leaf of `KVT_VALUE_MAX` fits a batch alone; smaller
  leaves fill a batch together. The replicator sends the batches of a
  pull as the puller hands leaves over, and considers the tree at the
  remote root once the last ACK is in.
- **The runtime applies.** `cell_event_next` and `cell_event_wait` look at
  the oldest event before the program does. A message on the sync endpoint
  is the runtime's: APPLY opens the default store if the program has not,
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
  the one pending batch, releases the event, and applies at the next
  `cell_event_next` or `cell_event_wait` with no writer open, with no
  notice to the program. The object's content stands until the ACK,
  and the replicator sends nothing before it.
- **The store alone.** The runtime's commit is of the store's space only.
  A program whose heap mirrors its store already lives with the store
  changing under it, since that is what sync is; one that commits heap
  and store together still does, and finds the sync's revisions in the
  store's history as it finds its own.

## 6) In `sv` and the tools

- `replicator=<cell>`: as `gateway=`, read by init; `run.sh` adds
  `vzrun`'s peer socket for it as it does for `peer=`, and `garden boot`
  adds it always.
  The replicator's boot endpoint and messages (section 3); the `sync`
  word and the OWNER Channels (section 5); EXITED to the replicator from
  init for every other cell's end, as to the gateway. `SYS_INSPECT_REPLICATOR` (16) marks the cell in
  `cells`.
- `SPACE_MAP` with `SYS_SPACE_MAP_SNAPSHOT`, `SYS_EVENT_REVISION`,
  `SYS_E_BUSY` and the exclusion rule (section 2).
- `SYS_BOOT_PEER` (9) and `SYS_BOOT_OWNER` (10): two boot message kinds,
  the first the one K3 decision 10 did without for a plain program and
  needs now that the Channel is one of three things a system cell gets.
- No new op: the snapshot is a flag of `SPACE_MAP`, the trees are found
  with `INSPECT`, the batches ride a Memory object through a Channel.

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
- **`apps/replicator`**: section 3.
- **`tests/journal`**: writes one entry, `<identity>-<boot>`, into its
  default store's tree, making it one if it is none, commits heap and
  store, and prints every entry in key order. Without a sync Channel it
  exits; with one it stays, printing the entries again at every sync
  notice, until `garden stop`.
- **`garden boot ... replicator=<cell>`**, `garden link`.

## 8) Acceptance

1. `./run.sh _build/tests/revision.bin _build/tests/revreader.bin`: ten
   committed records read through snapshots, ten `REVISION` events, no
   torn read, a fault record at the end.
2. `_build/kvtstest` passes with the collect mode's checks.
3. Two Gardens, `garden boot -n a gateway=0 replicator=1
   _build/apps/gateway.bin _build/apps/replicator.bin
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
7. Tiger style: every table in `sv`, `cell/` and `lib/kvts.c` fixed, every
   loop bounded, no recursion; nothing a peer or a program sends can
   fault the replicator or another program's runtime.

## 9) Order of work

The steps it was built in, which docs/measurements/ and the code name
by number.

1. `sv`: the snapshot mapping and `REVISION`; `tests/revision` and
   `tests/revreader`. Observable: acceptance 1. `REVISION` is queued per
   cell with one entry per handle, the newest generation, and delivered
   after FRAME and before the hand. The runtime's
   `cell_kv_open_snapshot` maps block 0, then the rest, and compares the
   two reports' generations: a commit between them is `KV_E_BUSY`, and
   the caller closes the handle and opens the space again, which the
   reader does in a bounded loop.
2. `lib/kvts.c`'s collect mode and its test. Observable: acceptance 2.
   `kvts_pull_begin_collect` is `kvts_pull_begin` with a flag: no writer,
   the key adopted for the leaf checks without `kvt_init`, and a leaf
   that wins filling `p->leaf` and pausing the frame, which stays in the
   input buffer until `kvts_pull_resume` runs the same frame on from the
   member after it, so no leaf is copied and nothing is bounded anew;
   `kvts_pull_status` says `KVTS_LEAF` while it waits. In this mode the
   embedder feeds whole frames, one per call, and bytes past a frame that
   paused are `KVTS_E_STATE`.
3. `apps/replicator`, `replicator=`, the boot messages, the rounds, the
   direct path, the exclusion rule and `SYS_E_BUSY`; `tests/journal`;
   `run.sh` and `garden boot`. Observable: acceptance 3. The replicator
   hears EXITED for every other cell, as the gateway does, and scans the
   spaces again then: a held store is pulled at the next round after its
   holder's exit. HELLO goes out once, at boot, into the port, which
   `vzrun` holds until a link comes; a second link carries no HELLO and
   the rounds go on from where they were. A hint written as a link closes
   is lost, and with it the pull until the next change: journaled pulls,
   later. `vzrun`'s peer bridge holds bytes it has read until a link
   comes. `garden link` ends on a cell's exit on each side, which
   journals that exit before the link connects never report, so
   acceptance 3 runs it with `-w`.
4. The owner path: the `sync` word, the OWNER Channels, SYNC_HELLO and
   APPLY, the runtime's apply and notice, the journal that stays.
   Observable: acceptance 4. The messages are cell/sync.h's, three of one
   shape; a batch's entry is the key and the leaf's entry bytes as they
   are in a tree, which the engine's collect mode hands over beside the
   parsed fields, so the runtime verifies each with `kvt_leaf_check`
   against its tree's key before the merge transaction begins, and
   nothing is half applied. A batch has no head with the sender's key,
   since only a store whose root is a tree is held by a cell and pulled
   this way, and a space that is no tree yet is pulled straight, where
   the engine adopts. One Memory object of 2 MiB carries every owner's
   batches, since sessions are one at a time. The runtime's
   `cell_event_next` looks at the oldest event first: HELLO it takes and
   maps; APPLY it applies, acknowledges and passes on, once, by the
   event's position; an APPLY while the program holds the writer it
   takes, applying at a later call with no notice, and `cell_event_wait`
   loops its WAIT, since the runtime may have taken the only event. The
   replicator watches eligible spaces, including potential trees, each watch a
   capability, so that a store that becomes a tree under a running
   program is heard.
5. The measurements, AGENTS.md, docs/concurrency.md 5.1 and 9.
   Observable: acceptance 5 and 6. `tests/kvrbench` writes 1,000 entries
   on an odd boot and 10 on an even one, exits on the first two boots and
   stays after, so that four links give the direct and the owner path at
   both distances; `tests/revision` and `tests/revreader` give the
   snapshot's and the REVISION's cost;
   docs/measurements/k4-step-5-numbers.md has them. A space is looked at
   only once its watch is in place, so that a commit between the
   replicator's INSPECT and the watch is not lost. `garden link -w`
   leaves the agent sockets alone, so that a `garden load` runs beside
   the link; without `-w` it holds them, and a `garden load` beside it
   waits for the link's end.

Later, not in K4: the directory, so that a tree one Garden has reaches
another that never ran its program; the lease, so that a raw space moves
between Gardens; pushed deltas inside a round, so that a change travels
without a walk; journaled pulls; the Pi's transport.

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
   capability to it meanwhile, so "no holder" is a fact `sv` keeps.
   (The lease: the right shape eventually, docs/concurrency.md 9, and more
   than this needs. Abort on a late holder: a race the holder's first
   write could win.)
7. **Stores pair by space id; a store one side alone has is skipped.**
   The same binary's default store is one tree by derivation. (Creating a
   space with a given id on the other side: the directory's question,
   and `sv` makes ids, docs/m2.md 1.)
8. **The replicator reassembles frames and hands the engine whole
   ones.** One framing, one parser, and the stream's level is never in
   doubt. (The engine returning the bytes after the frame that ended a
   session.)
9. **The collect mode hands leaves over one at a time** and the owner's
   batches are each a transaction, so a dropped link leaves a held store
   at some prefix of the pull, every entry of which a later pull would
   write the same; the direct path stays K3's one transaction. (Collecting
   a whole pull before applying: a buffer the size of a tree to bound.)
