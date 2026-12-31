# K3: sync between Gardens

Two replicas pull from one another over a byte stream. Each pull compares a
snapshot of the sender's tree with the receiver's records, adopts a key if
the receiver is empty, and merges newer leaves. In ordinary pull mode a
disconnect or error aborts the transaction. On the Mac, `garden link`
bridges two peer ports. The [replicator](kvr.md) schedules these pulls for
eligible stores. [Protocol implementation](../lib/kvts.c) · [Model tests](../lib/test/kvts_test.c)

## 1) The model

```mermaid
flowchart LR
  subgraph A["Garden A"]
    CA["cell: tests/kvsync<br/>the tree in its store<br/>lib/kvts: puller and server"] -- "messages" --> SA["Bedrock: the peer Channel"]
    SA -- "bytes" --> PA["console port 2"]
  end
  subgraph mac["the Mac"]
    PA --> VA["vzrun A: peer socket"]
    VA <-- "garden link a b" --> VB["vzrun B: peer socket"]
  end
  subgraph B["Garden B"]
    VB --> PB["console port 2"]
    PB -- "bytes" --> SB["Bedrock: the peer Channel"]
    SB -- "messages" --> CB["cell: tests/kvsync<br/>the same tree, by key"]
  end
```

- **The peer Channel.** Bedrock finds console port 2, "garden-peer", as it
  finds the agent port, and gives init one end of a Channel, SEND and
  RECV, which init moves to the cell `peer=<cell>` names as its boot
  capability, the way two cells hold the boot Channel; the other end is
  the port's, held by no cell. When `peer=` names the `source=` cell,
  init sends that endpoint to the source owner in a `SYS_BOOT_PEER`
  message before giving the gateway its source channel. When it names Home,
  or in a root boot with no other use for the port, init sends Home a clone
  of the endpoint in a `SYS_BOOT_CLIENT` message, and in a root boot again to
  each Home that the supervisor starts. Home links the
  [projects that a person shares](#projects-on-one-port) over it.
  Bytes from the port become messages of up to `SYS_MSG_MAX` bytes; a
  message sent is written to the port whole; the port's buffer is the
  back-pressure. Bedrock copies bytes and knows no frame. This is
  docs/m6.md 2 with a second port; bedrock/port.c is the code for both.
- **The link.** `vzrun peer=<socket>` listens on a Unix socket for the
  port, one connection at a time, a thread each way, and holds the
  guest's bytes until a connection comes: what a cell sends its peer must reach it. `garden link <a>
  <b>` connects to both instances' peer sockets and copies bytes between
  them for the specified duration (`-w`, 60 s by default). Two Gardens on one Mac
  are two `vzrun`s and one link; two Macs are a link whose far end is a
  TCP connection, later; a Pi is a port its host's TCP feeds, in its
  milestone. The cells and Bedrock are the same in every case.
- **A session** is a pull: the puller asks for the sender's root, then for
  the members of every node whose subtree it cannot prove equal to its
  own, level by level, and looks up every leaf it receives in its own
  tree; every difference goes to last-writer-wins and a winner from the
  sender is written with its own clock, as `kvt_merge` writes (docs/kvt.md
  4). `BYE` ends it; the puller commits. The sender answers from one read
  snapshot for the whole session, so the tree it describes is one tree.
  Both ways is two sessions, one after the other; the app decides when to
  pull.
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
  remote node's members are fetched. A pull never removes what only the
  puller has, so a local-only key needs no visit, which is why the walk
  is driven by the sender's nodes and not merge-joined at the branches
  as `kvt_diff` is. Bytes and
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
    Note over P: branches: compare each with the local node at its key#59; leaves: each looked up in the local tree#59; winners written with their clocks
  end
  P->>S: BYE
  Note over P: kvt_commit#59; the app's cell_commit
```

- **`kvts_pull_begin(p, t, root, now_ms, replica_id)`** opens the local
  reader on the committed root and prepares `PULL`. A direct pull opens
  its writer on a differing root or, for a snapshot, when the first
  `LEAVES` frame arrives. That frame follows `ROOT` without another
  request, so even a refused write consumes the whole answer.
  **`kvts_pull_out(p, buf, cap)`** gives the bytes to send, as many
  as fit, 0 when nothing is pending; **`kvts_pull_in(p, bytes, len)`**
  takes bytes from the peer in any fragmentation and runs the walk as far
  as they allow; **`kvts_pull_status(p)`** is WORKING, DONE or an error;
  **`kvts_pull_finish(p)`** commits the transaction when DONE, the count
  applied, and aborts it otherwise. A frame malformed, a key that is not
  the sender's, a member out of order, a level that is not the one asked
  for: the error, the writer aborted, `ERROR` to send.
- **The walk** is a frame per level on a stack of `KVT_LEVELS_MAX` + 1:
  the remote node whose members are being read (its key and its extent,
  the next remote key at that level or the parent span's end), the members
  in hand, and the member at hand. At a branch level, each member is
  compared with the local node at the same key: the same hash and the same
  extent (the next member's key is the next local node's key) is skipped;
  anything else is a `NODES` request for it and a frame below. A member is
  handled once its successor is in hand, so a `MORE` boundary waits for
  the next frame. At level 0 each member is looked up in the committed
  local tree with `kvt_get`, and every difference is decided as
  `kvt_merge` decides: the higher clock, an entry over none, the higher
  hash at a tie; a winner from the sender is `kvt_put_clocked` into the
  writer. One request is outstanding at a time; the requests are depth
  first.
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

- **For a plain binary**, the peer Channel is the boot capability of the cell `peer=<cell>`
  names: its end of a Channel whose other end is the peer port, with
  SEND and RECV, as a cell's end of the boot Channel to another cell is.
  Messages on it are bytes for `kvts_*_in`; `kvts_*_out` fills a buffer
  the app sends in pieces of `SYS_MSG_MAX`. The loop is one `WAIT`, as
  the gateway's is. No boot message and no new kind: a program that
  syncs over the boot Channel syncs over the peer Channel unchanged.
- **[The K3 tests](../tests/kvsync.h)** keep each outgoing piece until
  accepted. A send with `SYS_MSG_NOW | SYS_MSG_ROOM` that returns
  `SYS_E_AGAIN` waits for ROOM before retrying the same bytes,
  including on a peer port. On input the tests keep the
  unread tail of the current message across sessions. The change in
  `io.bytes_in` gives the bytes KVTS consumed before stopping at BYE.
  Both tests split HELLO across two sends. The small test sends the
  last BYE and HASH together so a boot Channel exercises both boundaries
  regardless of how a peer port groups its reads.
- **`tests/kvsync`** holds a tree in its default store's root 0 and the
  peer Channel, or, beside a second `tests/kvsync` in one Garden, the boot
  Channel between the two cells, which carries the same bytes. Each side
  says HELLO with the replica id its store's id and the store's identity
  give it (docs/kvt.md 5: one binary in two Gardens is one tree key and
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
- **Bedrock**: `peer=<cell>` as `gateway=`, read by init; bedrock/port.c, a port
  per purpose, the agent's and the peer's, each a Channel; a port whose
  endpoint's last RECV capability has gone reads no further
  (docs/mailbox.md 13, decision 18). `vzrun peer=<socket>`: port 2 and its
  socket. `garden link <a> <b>`: the copy loop; `garden boot` passes
  `peer=<cell>` to Bedrock, asks `vzrun` for the port at every boot (a root
  of the boot space may name a replicator, and a restart keeps `vzrun`'s
  devices), and gives a named instance a store image of its own,
  `_build/<name>.store.img`, since two Gardens cannot share one. The
  store's superblock has an **identity**, 16 random bytes drawn at format
  (docs/store.md), which every cell's boot info carries and the replica id
  mixes in. No new op.

### Paired filesystem link

The explicit filesystem test link joins two owners of one filesystem and stays
open. Init gives the [G transport](../src/sys/fs/transport.g) the peer port
and a session on the [filesystem owner](../src/sys/fs/peer.g). Both are duplex
Mailboxes. Only the owner holds the archive and init's grants. The transport
sees complete records of granted writers and nothing else.

A record is one `GRDNFIL7`. In a project a new record is a
[`GRDNFIL9`](store.md#projects-with-branches-grdnfil9) with a v7 or v8 payload.
A v8 payload carries the contents of its file. Records from before projects had
branches travel unchanged, as `GRDNFIL7` or
[`GRDNFIL8`](store.md#inline-plain-project-close-grdnfil8). A send grant hands
over the contents that its records brought. One that only renames a file or
sets its type brought none.

**Connect.** A transport sends raw byte 253 (restart) and a 16-byte connection
ID, each byte as two nibbles, high first. It sends them again after 1 second,
then 2, 4 and so on up to about 8 minutes, and at once when the peer calls. The peer answers with raw byte 254 (ready), its own
ID and the requester's. Each attempt has a new ID, the mount epoch combined
with an attempt number. An end discards bytes until a ready echoes its ID, and
then answers with a ready for the other. A restart interrupts any partial
read, unless it repeats the request answered last. Data bytes 252 through 255
travel as 255 followed by 0 through 3, so a control wins over a truncated
escape. Raw byte 252 is for [several projects on one port](#projects-on-one-port).
The host forwards the stream unread.

**Greet.** Each end sends its mount epoch and filesystem ID. An end that
reads another filesystem starts over. The owner hears the other mount's epoch,
which a `peer` grant stands for. The end with the lower epoch pulls first.

**Compare.** Both use a volatile KVT with key
`SHA256("GRDNFSI2" || filesystem[16])`. A leaf key is the big-endian uint64
author sequence and the SHA-256 of the complete record. It has clock 1 and an
empty value. Distinct contents at one sequence give two keys, so the owner can
detect an identity conflict. The puller lists its records under pull grants,
the server those under send grants. The puller answers with the 40-byte keys it
lacks and a zero key. The two ends then change roles.

**Stay in step.** Both ends now send at once. A sender offers what the peer
lacks in its own archive order, which puts every ancestor first. It continues
with each new record once that record is durable on its own disk. The owner
wakes the transport for each. Nothing polls.

| Frame | Fields after the kind byte | Meaning |
|---|---|---|
| 1 `GROUP` | slot u32, key 40 bytes, size u32 | A record starts. |
| 2 `PART` | size u32, up to 1,024 bytes | Its next bytes. |
| 3 `ACCEPT` | slot u32 | The record is complete, checked and durable here. |
| 4 `WAIT` | slot u32 | An ancestor is missing. Nothing was stored. |
| 5 `CREDIT` | bytes u32 | Part bytes taken out of the port. |
| 6 `IDLE` | 0 | Nothing left to offer. |
| 7 `REFUSE` | slot u32 | The owner's checks refused the record. |
| 8 `LATER` | slot u32 | The owner had no room or was busy. Nothing was stored. |
| 9 `WANT` | slot u32, Blob ID 32 bytes | These contents are missing. The record names them, or the branch it changes needs them. |
| 10 `BODY` | 0, descriptor 64 bytes | Contents start. `PART`s follow, as for a record. |
| 11 `SHOWN` | slot u32 | The record can be read here. `ACCEPT` follows once it is durable. |
| 12 `GONE` | slot u32 | The contents just asked for were given up here with a closed branch. |

**Contents first.** A save becomes visible only when all of it can be read. A
v8 payload carries its contents. For any other record the receiving owner looks
for each file's contents and asks for the first it lacks, unless the record
changed nothing. The sender's owner reads them only if its grant allows the
record, and the record or a save it builds on brought them. For an earlier save
the grant has to allow that save's own record too. The receiver checks them
against their Blob ID and tries the record again, or asks for its next
contents. The sender holds back the records behind it until it can be read
there. Contents whose record never lands stay on the receiver's disk, so an
admitted writer can fill it. A receiver that already has contents does not ask,
which tells a peer that knows a descriptor so.

**Contents that a closed branch gave up.** Alice closes Notes, and her full
disk [gives up](file_system.md#branches-of-a-project) its files. The saves on Notes
stay, since other records can follow them.

- Carol is new and gets the project from Alice. She asks for the files of the
  first save on Notes, and Alice answers `GONE`. Carol takes the save without
  them. She learns of the close a few records later. Until then Notes is open
  on her disk and its files return `Unavailable`. She can't publish it, save
  on it or start a branch from it (`Missing`), and can't pass its saves on. If
  the link ends there for good, or no grant names who closed Notes, that is how it
  stays until she closes it herself or the close reaches her another way.
  A peer that has the files doesn't repair the open branch by itself. Carol
  asks for them when a new branch or Main takes up those saves.
- Alice never says `GONE` about a file that an open branch needs. That is
  damage, and she refuses to send the record. Somebody else may have it.
  Carol does the same before she has the close. After that she sends the
  record on the next connection.
- Carol never believes it of Main, which can't be closed. She refuses such a
  record, and can still get it from somebody who has the files.
- Ben was away. He still has the files, saved more on Notes, and goes on with
  that on a new branch. When the new branch reaches Alice, her owner finds that
  it needs files she gave up, and asks Ben for them with `WANT` before it shows
  the branch. It does the same for a save that brings the work of a closed
  branch to Main. Ben's grant has to name who wrote those files, even if Alice
  has that writer's records already. Without it Ben refuses, and the record and
  all that follows it stay with him until a later link names the writer. The
  same holds for a `GONE`, and for files that Alice wrote herself on an earlier
  mount. Alice's grant has to name the writer too, or she refuses the records
  that Ben then offers again. It doesn't decide about the files. She asks only
  for contents named by a record that she has taken or that her grant allows,
  and checks them against its Blob ID.
- A small save does not hold back the ones behind it. If `WANT` answers one of
  those, the sender offers it again and waits this time.

A sender has at most 512 KiB of parts without credit, or 64 KiB if it shares
the port with other projects. This keeps large records from filling the 1 MiB
port behind them. It offers a waiting record again
after the next one the peer accepts, a `LATER` one after 30 seconds, then
60 and so on up to an hour, and all of them on every connection. A refused record stays with its writer. Its
descendants wait, and everything else continues. An end that is owed an answer for five seconds opens a new connection, as does
one that reads a broken frame. After connections that fail before both ends
are in step it pauses up to 8 seconds. An idle link has no deadline.

**Visible, then durable, then accepted.** The receiving owner publishes a
record without waiting for the disk, as it does a program's own queued save.
Programs there can read it at once. A power cut in that moment takes the
record and everything saved on top of it, and the sender still counts it as
missing. The owner waits for the disk 25 ms later, when Bedrock's own flush
has usually ended, or finds that a local synchronous save has already done
so. It then tells the transport, which sends `ACCEPT` for every record that
is now durable. `SHOWN` goes out at once, so a run of larger saves waits for
one flush and not for one each. A record leaves its sender only once it is
durable on the sender's own disk.

After a cut both ends compare again. A record the receiver made durable before
its `ACCEPT` was lost is then in both inventories. A record offered twice is
accepted by its digest.

[`std.kvts`](../src/std/kvts.g) gives the transport one in-memory key set per
cell. `reset` starts a new set, `insert` adds keys and `begin` seals it for a
pull or a serve. The [runtime](../cell/inventory.c) calls the C engine. `next`
copies an outgoing frame or a missing key into G memory, requests a frame from
`feed`, or reports completion or an error. The transport drains outgoing
frames before acting on errors. Resetting also discards an interrupted walk.

```mermaid
sequenceDiagram
    participant A as Alice's filesystem
    participant T as Transports
    participant B as Ben's filesystem
    A->>T: Inventory of what Ben may have
    B->>T: Inventory of what Alice may send
    T->>T: Compare, then the same in the other direction
    T->>A: Read what Ben lacks, oldest first
    A->>B: GROUP and PARTs
    B->>B: Check writer, scope and ancestors, resolve, publish
    B->>B: Durable at Ben
    B->>A: ACCEPT
    Note over A,B: Both wait. Alice now saves Weather.
    A->>A: Durable at Alice
    A->>T: CHANGED
    A->>B: GROUP and PARTs
    B->>A: WANT, if a file's contents are missing
    A->>B: BODY and PARTs
    B->>B: Publish and wake the programs that wait for that file
    B->>A: SHOWN
    B->>B: Durable at Ben
    B->>A: ACCEPT
    Note over A,B: If either restarts, connect and compare again
```

### Projects on one port

A Garden has one port to another Garden, and Home may share up to eight
projects. [A cell of its own](../src/sys/home/link.g) holds the port. It
[pairs](pairing.md) with other Gardens, knows them again, and seals all that it
sends. It also starts one [transport](../src/sys/fs/transport.g) for each project
that both ends share with each other, and carries what those say.

```mermaid
flowchart LR
  subgraph Anna["Anna's Garden"]
    HA[Home] -- "Weather is for Ben" --> LA[link cell]
    VA[vault] -- "pair secret" --> LA
    WA[Weather's cell] <--> TA[transport] <--> LA
  end
  LA <-- "sealed frames" --> P((port)) <--> LB
  subgraph Ben["Ben's Garden"]
    LB[link cell] -- "Ben has Weather offered" --> HB[Home]
    VB[vault] -- "pair secret" --> LB
    LB <--> TB[transport] <--> WB[Weather's cell]
  end
```

**A frame** starts and ends with byte 126. Inside it, 126 and 125 are escaped as in
[RFC 1662](https://www.rfc-editor.org/rfc/rfc1662#section-4.2). It holds a kind, the
8-byte number of a connection and a body. The port keeps no message bounds and a cut
can lose any byte, so a reader goes on at the next 126. The caller makes up the
number, and a frame with any other is dropped. That takes care of what the port
kept while nobody was linked.

| Kind | Body | Meaning |
| --- | --- | --- |
| `CALL` 1 | 1 if a person wants to meet, else 0 | A new connection. The answer is the first message of the [handshake](pairing.md). |
| `SAY` 2 | A message of the handshake, or a sealed record | |
| `NAMED` 3 | A made-up name | Sent every 2 seconds while a person looks for another Garden |
| `BYE` 4 | | This connection is over. Anybody can say so. |

**A sealed record** holds 0 to keep the connection up, 1 with the projects shared
with the Garden at the other end, or 2 with a filesystem ID and what its transport
says. The list always has room for eight, so its size tells nothing. A Garden sends
it first of all and again when it changes for the one at the other end.

A Garden that knows others and has no connection calls after 1, 2, 4 seconds and so
on up to every 32. If both call at once, the call of a person who pressed goes
first, and then the lower number. An unproven end has 5 seconds for each message,
and people have a minute to compare symbols. A connection is over after 15 silent
seconds, and each end speaks at least every 5.

A project that takes its bytes slowly holds up the ones behind it on the port,
and whoever is at the other end may not read what is sent. Neither holds up a
person who stops sharing. The link cell reads the port, writes to it, obeys Home
and waits for the vault in four coroutines, and a stop ends that project's
transport at once. At most one record that was already on its way still goes out.

If a transport ends, the link cell starts another a second later. The
filesystem owner serves one at a time, and none for a project that it could
not open. If the link cell itself cannot start, or ends, Home tries again
every two seconds and then says again who has which project.

**Who may read and write.** Sharing a project with a Garden gives it the whole
project, every branch and its history, and takes records of any writer from there.
`fs.peer.whole` says so in the project's own cell. The one exception is a new record
in the name of this mount. Pairing says which Garden is at the other end. It doesn't
say who wrote a record, since that Garden can name any writer. This is a paired
link between Gardens that trust each other, not [membership](file_system.md).
Nobody else gets anything, and a Garden never hears of a project that is not shared
with it. Personal cannot be shared.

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
- **`tests/kvsync`**: section 5.
- **`tests/kvsyncbench`**: the numbers of acceptance 4: a snapshot of
  10,000 entries into an empty peer, then pulls 10 and 1,000 entries
  apart, each in frames and bytes each way, round trips and time, over
  the boot Channel beside itself or through `garden link`; nothing is
  committed, so a run starts over.
- **`garden link`**, and `garden boot -n a gateway=0 peer=1`.

## 7) Acceptance

1. `_build/kvtstest` passes in the host tests under the sanitizers, with
   every check of section 6.
2. Two `tests/kvsync` in one Garden: both print one root hash after the two
   pulls; a reboot of both prints it again.
3. Two Gardens on the Mac, `garden boot -n a gateway=0 peer=1
   _build/apps/gateway.g.bin _build/tests/kvsync.bin`, the same as `b`,
   `garden link a b`: both print one root hash; `garden halt` both;
   booted and linked again, both print one hash over the entries of both
   boots.
4. docs/measurements/ has: a pull 10 and 1,000 entries apart between two
   cells, in frames, bytes, round trips and time; the snapshot of 10,000
   entries; the same through `garden link` between two Gardens.
5. `tests/hello`, the K1 and K2 apps, `sys.gateway.main` and `garden`
   unchanged.
6. `lib/kvts.c` allocates nothing, every buffer is fixed, every loop is
   bounded, no function recurses, and nothing a peer sends can make a
   cell fault.

## 8) Scope of synchronization

For [branches in one history](file_system_plan.md#branches-in-one-history),
replicate authorized groups and branch assignments through one
collection inventory. Repair missing dependencies through the same
path. A writer can alternate between two branches. Sequence order
helps find missing records but only selected parents establish ancestry.
Learning Anna's work leaves Ben's branch untouched. A missing payload
can arrive on demand. Report it unavailable until verified.

Test two offline advances of Main, duplicate and relayed delivery,
both orders, a late third advance and restart during repair. Replicas
must converge on the same alternatives without Source. Resolving them
is another publication. Reuse ordinary waits. Measure first visibility,
local durability and durable receipt separately, then repeat the
[verified peer read](measurements/project-peer-reads.md) on two machines.
Distinguish the plain paired control from enrolled writers.

Two empty trees yield SAME. The puller checks incoming leaves by point
lookup and keeps local-only entries. Each direction uses its own session.
The peer engine synchronizes tree roots. Pushed transaction deltas,
journaled pulls across disconnect and leases for raw spaces remain open.
[Replicator scope](kvr.md#9-replication-limits)

For [versioned directories](file_system_plan.md#versioned-directories),
measure the existing paired inventory pull first. Compare sending just
the complete committed edit group over an already open link, using the
same owner validation, causal dependencies and merge on both paths.
Keep pull for initial sync, missing groups, overflow and reconnect.
Bound queued work and let a slow peer catch up by pull. Avoid a second
durable journal or a new wire operation unless measurements justify it.
An absent entry in a delta says nothing about deletion. Never coalesce
away a concurrent head or part of a group.

Time a second client's read of the changed bytes. Descriptor admission
alone cannot establish visibility. Record local visibility, peer read,
durable close and peer durability separately. Preserve synchronous
close and retry semantics. Before propagating provisional edits, test
power loss on either end and both together, including a peer committing
a dependent change. A durable child needs recoverable prerequisites.
Compare batching barriers with changing the transport.

## 9) Decisions

What else was considered is in parentheses.

1. **A Channel is the stream, a console port carries it, `vzrun` bridges
   it to a socket, `garden` joins two.** It is docs/m6.md 2's port a
   second time: the cell and Bedrock know bytes and messages, and the Mac
   already has the network. (A virtio network device and TCP in the
   Linux kernel: a network stack in a kernel built from tinyconfig, and
   sockets in Bedrock, for a first version that runs on one Mac; it may yet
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
   Channel and the clock; Bedrock stays bytes. (In Bedrock: it would parse the
   tree. A replicator cell: it needs a reader in another cell, which came
   with K4, docs/kvr.md 2; section 8.)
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
7. **The walk is driven by the sender's nodes.** A pull never removes
   what only the puller has, so a local-only key needs no visit, and no
   branch-level merge-join is needed over a wire. (A two-sided
   walk as `kvt_diff`'s: it would need the sender's previous node's
   members whenever the puller has a node the sender lacks.)
8. **One request outstanding at a time, depth first.** The state is one
   frame each way and a stack. (Batched requests, kvdb's: fewer round
   trips, the refinement once the measurement says the round trips cost.)
9. **`SYS_SPACE_SYNCED` stays unread.** It was stored for raw spaces'
   whole-object sync under a lease, which is not this; it is not deleted,
   since the store's format is the contract. (Reading it to mean "this
   store's root 0 syncs": a policy Bedrock would then have to carry out.)

10. **A plain sync cell receives the peer Channel as its boot capability.**
    A cell that syncs over the boot Channel to another cell can run unchanged.
    The replicator and the [source owner](running.md#share-a-program-between-two-gardens)
    also serve local callers, so init grants the port in a `SYS_BOOT_PEER`
    message when their boot roles select it.
11. **The store has an identity, and the replica id mixes it in.** Two
    Gardens running one binary derive one tree key from one store id,
    which is right, and would derive one replica id, which is not; the
    identity, 16 random bytes in the superblock, tells them apart and is
    born with the store, as a replica is. (A replica id the program
    draws and keeps in its heap: every program would repeat it, and
    `cell_store_tree_key` would lie. A random id per boot: the clocks
    would name a different replica every boot.)

The lower replica id serves first and the higher pulls first, so that two
Gardens that find each other sync without being told who starts.
`garden link` to an instance whose socket has no listener fails at once,
by the socket's refusal. Open: whether a pull should run on every message
from the peer or on a timer.
