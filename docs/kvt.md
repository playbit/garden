# K2: the tree, for diff and merge

Status: K2 done 2026-11-08, every acceptance criterion of section 7 met;
section 8 says how each step went. Specification of 2026-11-08, first
version, after K1 (docs/kv.md, done 2026-11-08) and the default store
(docs/kv.md decision 13). It
replaces the K2 direction of docs/kv.md 7. The normative design is
docs/project.md section 5 (structure comes on top of spaces) and
docs/concurrency.md 5.1 (structured objects merge by record, clocks on
the records). The precedent is Playbit's kvdb
(`~/playbit/archipelago/playbit/kvdb`: README, `src/tree.rs`,
`src/encoding.rs`, `src/clock.rs`), whose design this mirrors and whose
code and bytes it does not share. Section 9 lists the decisions.

## Goal

A root of a store can be a **tree**: the same ordered map, every entry
carrying a clock and a hash, and above the entries a Merkle tree whose
shape is a function of the entries alone. So two roots with the same
entries are byte-identical and have one root hash; two roots that differ
are compared in work proportional to the difference, not their size; and
a fork merges back into its parent by record, the last writer winning by
clock. Clocks are hybrid logical clocks over a wall clock `sv` gives
through the ring. K3 runs the same comparison over a wire between two
Gardens; K2 runs it between two roots of one store, in memory.

Observable: `_build/kvttest` passes under the sanitizers; `apps/kvt`
builds the same entries in two orders in two roots and gets one hash,
forks, edits both sides, merges both ways and gets one hash again;
`apps/kvtbench` says what the tree costs over the map.

## Scope

- **A layer over K1's map.** `lib/kvt.c` uses `lib/kv.h` and nothing
  below it: the pages, transactions, roots, forks and compaction are K1's,
  unchanged. kvdb keeps its tree the same way, as entries of a plain
  ordered store under a level byte (decision 1).
- **One leaf layout**, the full hash in every entry (decision 2).
- **Keyed SHA-256**, on the instructions every cell has (decision 3).
- **Hybrid logical clocks** of 64 bits, one per transaction (decision 4).
- **The tree is re-chunked after every operation** (decision 5).
- **Tombstones.** A deletion is an entry that says so, with its clock.
- **Diff as an iterator, merge as last-writer-wins by clock** (decision 7).
- **`SYS_OP_TIME`**, the wall clock through the ring (decision 9), with
  `vzrun` handing the launch time to `sv`, since the Garden kernel has no
  real-time clock.
- **Out:** K3's transport and protocol; replica-local entries, whose key
  byte is reserved; compacting tombstones away ("forget"); any resolver
  but last-writer-wins, since the diff iterator is the hook for an app's
  own; the language surface; the inspector reading trees; a tree over a
  root that already has entries.

## 1) The model

```mermaid
flowchart TB
  M["0x80: the tree's meta entry#59; magic, branch factor, replica id, clock, hash key"]
  R["level 3, one node, the anchor: the root#59; its hash is the tree's"]
  R --> B2["level 2 nodes: one per chunk of level 1, keyed by the chunk's head"]
  B2 --> B1["level 1 nodes: one per chunk of leaves, the first the anchor"]
  B1 --> L["leaves: 0x00 ++ key, then hash, flags, clock, value"]
  L -. "a head: hash byte 0 below 256 over the branch factor, or the level's first" .-> B1
```

- **Entries.** A user key is 1 to `KVT_KEY_MAX` = 510 bytes, K1's 511
  less the prefix byte; a value is 0 to `KVT_VALUE_MAX` = `KV_VALUE_MAX`
  less the 41-byte header. The map holds the entry under the key
  `0x00 ++ key`, its value the **leaf**: `hash[32] flags[1] clock[8]
  value`. The hash is of the key, the flags, the clock and the value
  (section 2), so a change to any of them changes it; a deletion is a
  leaf with the TOMBSTONE flag and no value, which keeps its place in the
  order and in the hashing, so that deletions merge and sync like writes.
- **Levels and chunks.** Level 0 is the leaves. At every level the first
  node and every node whose hash byte 0 is below 256 over the branch
  factor is a **head**; a **chunk** runs from a head to the next. Each
  chunk has one parent node at the level above: key `L+1 ++ head's key`,
  except the first chunk of a level, whose parent is the level's
  **anchor**, key the byte `L+1` alone, which sorts first; value the
  chunk's hash. Level 1 exists when there is a leaf; level `L+1` exists
  when level `L` has two nodes or more; the top level has exactly one
  node, the anchor, and its hash is the tree's **root hash**. An empty
  tree has no levels and the zero hash. Because a node is a head by its
  own hash, the shape is a function of the entries and the hash key
  alone: two trees with the same entries are byte-identical, and a change
  moves the heads around itself and nowhere else. This is the prolly tree
  of noms, Dolt and kvdb.
- **The branch factor** is the average chunk size asked for, 2 to 128,
  32 by default (decision 10), stored in the meta entry. One hash byte
  decides, so the threshold is a whole number of the 256 values and the
  average produced is 256 over it: exact when the factor divides 256.
- **The meta entry**, key `0x80`, sorts after every tree key, so the root
  node is the entry just before it: a reader finds the root hash with a
  seek to `0x80` and one `kv_prev`. It holds the tree's magic, version,
  branch factor, replica id, clock and hash key (section 2). A root is a
  tree from `kvt_init` on; the key byte `0x81` is reserved for K3's
  replica-local entries, outside the tree.
- **Forks.** A fork of a tree root is a tree with the same hash key and
  the same clock, which then advance apart; `kvt_merge` brings one back
  into the other (section 4). Plain roots and tree roots live in one
  store side by side; a `kv_put` to a tree root is the app's error, which
  `kvt_verify` reports and nothing prevents (decision 11).

## 2) The format

Into docs/store.md as "The tree", after "The key-value store", before
`apps/kvt` first writes one (acceptance 1). Little-endian except the
clock, which is big-endian so that byte order is clock order.

### The leaf

The value of a map entry whose key begins with `0x00`:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 32 | hash | SHA-256 of `hash_key ‖ 0x00 ‖ key_len (2, LE) ‖ key ‖ flags ‖ clock (8, BE) ‖ value` |
| 32 | 1 | flags | bit 0 TOMBSTONE: a deletion, the value empty; other bits zero |
| 33 | 8 | clock | the hybrid logical clock of the transaction that wrote it |
| 41 | | value | 0 to `KVT_VALUE_MAX` bytes; none for a tombstone |

### The branch node

A map entry whose key is a level byte `1` to `KVT_LEVELS_MAX` followed by
its chunk head's user key, or the level byte alone for the anchor; its
value 32 bytes: SHA-256 of `hash_key ‖ level ‖ h1 ‖ h2 ‖ …`, the hashes of
the chunk's members in key order, a leaf's from its header, a branch's
its value.

### The meta entry

The value of the map entry with the one-byte key `0x80`, 64 bytes:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNTREE`, which is the integer `0x454552544E445247` |
| 8 | 1 | version | 1 |
| 9 | 1 | flags | zero |
| 10 | 1 | branch_factor | 2 to 128 |
| 11 | 5 | | zero |
| 16 | 8 | replica_id | this tree's, for diagnostics; not hashed |
| 24 | 8 | clock | the tree's clock: of the last committed transaction, big-endian |
| 32 | 32 | hash_key | the key of every hash in the tree, shared by every fork and replica |

### The clock

A 64-bit hybrid logical clock: the high 48 bits the physical part,
milliseconds since 2026-01-01T00:00:00 UTC, the **Garden epoch**; the low
16 bits a counter. A clock whose counter is 65,535 has no successor. Rules
(Kulkarni, Demirbas, Madappa, Avva, Leone 2014), with `l` and `c` the
tree's clock, `pt` the physical time of the event:

- A write transaction: `l' = max(l, pt)`; `c' = c + 1` if `l' = l`, else
  0. Every entry of the transaction carries `(l', c')`, so the entries of
  one transaction are told apart from the next's, and a sync respects
  transaction boundaries, as kvdb's does.
- A merge, receiving a clock `(ml, mc)` from the source: `l' = max(l, ml,
  pt)`; `c' = max(c, mc) + 1` if `l' = l = ml`; `c + 1` if `l' = l`; `mc +
  1` if `l' = ml`; else 0. The entries applied keep the clocks they were
  written with (decision 8).
- A `pt` before the Garden epoch, from a host with no clock, is 0: the
  logical part then orders the tree's own transactions, and last writer
  wins across trees means little; section 5 is what keeps that from
  happening on the Mac.

### Constants

In `lib/kvt.h`, with their reasons.

| name | value | why |
|---|---|---|
| `KVT_KEY_MAX` | 510 | `KV_KEY_MAX` less the prefix byte |
| `KVT_HEADER` | 41 | hash, flags, clock |
| `KVT_VALUE_MAX` | `KV_VALUE_MAX` − 41 | the leaf fits a K1 value |
| `KVT_LEVELS_MAX` | 32 | at a branch factor of 2 a tree of 2³² leaves; a store holds far fewer entries than that. The key byte allows 127; `kvt_verify` refuses deeper |
| `KVT_BRANCH_FACTOR` | 32 | the default: a tree of a million entries is four levels, a chunk's hash 1 KiB |
| `KVT_EPOCH_MS` | 1,767,225,600,000 | 2026-01-01T00:00:00 UTC in milliseconds since 1970 |

## 3) Operations

The layer's state is a `struct kvt` the embedder owns, pointing at its
`struct kv`: the writer's transaction clock and the tree's meta fields,
a key buffer for the prefixed keys, the hasher's state, and the diff's
frames. Every function takes it. Transactions are K1's: a tree reader is
a `kv_begin_read`, the tree writer is the one `kv_begin_write`, and
`kv_abort` is the abort.

- **`kvt_init(t, root, hash_key, replica_id, branch_factor)`**: an empty
  root becomes a tree, in a transaction of its own that writes the meta
  entry with a zero clock. `KV_E_INVALID` when the root has entries or is
  a tree already; `KV_E_BUSY` when the writer is open. The embedder
  derives a hash key for the default store from the store's space id,
  which `sv` made random, and a replica id from the id and the store's
  identity (decision 12).
- **`kvt_info(t, txn, &info)`**: the meta fields and the root hash of
  the tree the transaction reads; `KV_E_INVALID` for a root that is not a
  tree.
- **`kvt_begin_write(t, root, now_ms)`**: `kv_begin_write`, the meta
  entry read, the transaction clock advanced from `now_ms` by the write
  rule; `KVT_E_CLOCK` when the counter has no successor, the writer then
  not open. `now_ms` is the embedder's: `cell_time()` less the Garden
  epoch in a cell (section 5), a fake clock in the test.
- **`kvt_put(t, txn, key, key_len, value, value_len)`**: the leaf's
  hash, the leaf into the map under `0x00 ++ key` with the transaction's
  clock, then the re-chunk from that key (section 3.1). **`kvt_del`**
  writes a tombstone the same way, whether or not the key was there: a
  replica may have it.
- **`kvt_get(t, txn, key, key_len, &entry)`**: the entry's value, length
  and clock; `KV_E_NOTFOUND` for a key absent or deleted, with the
  tombstone's clock in the entry for the latter, so that an app can tell
  deleted from never there. **`kvt_seek`, `kvt_next`, `kvt_prev`** walk
  the entries by user key, skipping tombstones, over a `kv_cursor`.
- **`kvt_root_hash(t, txn, out)`**: the top node's hash, zero for an
  empty tree.
- **`kvt_commit(t, txn)`**: the meta entry with the transaction's clock,
  then `kv_commit`: the transaction's number.
- **`kvt_verify(t, root)`**: every leaf's hash recomputed and compared;
  then level by level, streaming, the chunks of level `L` hashed and each
  compared with the stored parent at `L+1`, and the parents counted
  against the level's nodes; the top level one node; the meta entry's
  fields in range; no key with another first byte but `0x81`.
  `KV_E_CORRUPT` with the reason in `t->reason`, as K1's.

### 3.1 The re-chunk

After a leaf at user key `k` is written, with `lo = hi = k`, at each
level `L` from 0 up:

1. **The window.** Its start is the head before the head of the chunk
   that holds the node at or before `lo` (two heads back, or the level's
   first node), since a node that stops being a head merges its chunk
   into the one before; its end is the first head after `hi`, exclusive,
   or the level's end, since whether a node is a head depends on its own
   hash alone.
2. **The chunks** of the window, by the head rule, each hashed into its
   parent node at `L+1`: the anchor's key for the level's first chunk,
   the head's key otherwise.
3. **The difference** against the stored nodes of `L+1` whose keys fall
   in the window: a parent that is new or changed is put, one whose head
   is gone is deleted. The changed keys become the next `lo` and `hi`.
4. **Stop** when nothing at `L+1` changed; or when level `L+1` has one
   node, which is the root, after deleting every node above it, since
   the tree may have shrunk.

Every loop is over the nodes of a level in a key range, bounded by the
entries of the store; the levels by `KVT_LEVELS_MAX`. The code is one
function over a window, so a bulk build, which re-chunks a whole level,
and an incremental update agree by construction, as kvdb's do.

### 3.2 What it costs

A put is one leaf hash, the leaf's `kv_put`, and per level two or three
chunk hashes of about the branch factor times 32 bytes with their
`kv_get` and `kv_put`: at a factor of 32 and four levels, about 12 KiB
hashed and a dozen map operations, of which the first in a transaction
copy their path. The estimate is tens of microseconds a put;
`apps/kvtbench` says (acceptance 4). kvdb pays the same; its compact
leaves save 31 bytes a small entry at the price of recomputing their hash
in every chunk hash above them, which decision 2 declines.

## 4) Diff and merge

```mermaid
sequenceDiagram
  participant D as kvt_diff
  participant A as tree A (a reader)
  participant B as tree B (a reader)
  D->>A: root hash
  D->>B: root hash
  Note over D: equal: done. Else from the lower top level down
  D->>A: level L nodes in the span
  D->>B: level L nodes in the span
  Note over D: a key in both, equal hash, equal next head: skip the span#59; else push the span one level down
  D->>A: level 1: the leaves of the span
  D->>B: level 1: the leaves of the span
  Note over D: merge-join by key#59; every difference out, one at a time
```

- **`kvt_diff_begin(t, txn_a, txn_b, &d)`** and **`kvt_diff_next(t,
  &d)`**: the differences between the trees two transactions read, one
  per call, in key order: the key, A's entry or none, B's entry or none,
  tombstones included; `KV_E_NOTFOUND` at the end. The walk: equal root
  hashes, done. Otherwise, from the lower of the two top levels down,
  over a span of keys, the nodes of A and B are merge-joined by key: a
  key in both with equal hashes whose next heads are the same key proves
  the span under it identical and is skipped; every other span goes one
  level down, depth first, with a frame per level of a span and two
  cursors; at level 1 the leaves of the span are merge-joined and each
  difference comes out. Work is proportional to the differing spans,
  which is what the shape buys. The frames are `KVT_LEVELS_MAX` deep;
  nothing recurses.
- **`kvt_merge(t, dst_root, src_root, now_ms)`**: one transaction on
  `dst`: the writer opened with the clock advanced by the receive rule
  over `src`'s clock; a reader on `src` and a reader on `dst` as
  committed, which the writer's copy-on-write leaves untouched; the diff
  between those two; for each difference the winner by **last writer
  wins**: the entry with the higher clock, an entry over none, and at
  equal clocks the one with the higher hash, so that both sides decide
  the same way; a winner from `src` is written into `dst` with the clock
  it has, through the same path as a put, tombstones included; then the
  commit. The count applied. Two trees merged into each other then hold
  the same entries with the same clocks, so they are byte-identical and
  their root hashes equal: the test of acceptance 2.
- An app that wants another rule walks the diff itself and writes what
  it decides with `kvt_put`, at its own clock.

## 5) The time op and the embedders

- **`SYS_OP_TIME`** (24): no arguments; the result is the host's wall
  clock in nanoseconds since 1970-01-01T00:00:00 UTC. In `sv` it is
  `CLOCK_REALTIME`, except that the Garden image has no real-time clock
  (its kernel has no RTC driver, and the host's time never reaches a
  Virtualization.framework guest without one), so `vzrun` appends
  `time=<milliseconds since 1970>` to the kernel command line at launch,
  the kernel passes it to `sv`'s environment as it does `fork=`, and
  `sv` serves that plus the monotonic clock since it read it. Time enters
  a cell through the ring, as docs/concurrency.md 5.2 requires.
  `cell_time()` in the runtime; `kvt_now_ms(unix_ns)` turns it into the
  clock's milliseconds, 0 before the Garden epoch.
- **`kv_put2`** in K1: a put whose value is two parts, the header and the
  bytes, so that a leaf of up to `KVT_VALUE_MAX` is written without a
  megabyte of scratch to join them. Its caller is `kvt_put`; the model
  test covers it beside `kv_put`.
- **`cell/kv.c`**: `cell_store_tree_key(hash_key, &replica_id)` derives
  the hash key from the default store's space id, and the replica id
  from the id and the store's identity (docs/store.md, the superblock;
  docs/kvts.md decision 11), for `kvt_init`; `cell_time()` is the op. The app owns its `struct kvt`
  and attaches it to a store with `kvt_attach(t, s)`.
- **The `Makefile`**: `lib/kvt.c` joins `lib/kv.c` in the cell runtime and in
  a second Mac test, `_build/kvttest` from `lib/test/kvt_test.c`, run on
  every build; `sv` takes neither.

## 6) Programs

- **`lib/test/kvt_test.c`**: a model, a sorted array of (key, value,
  clock, tombstone); random operations in transactions on a tree root at
  branch factors 2, 4 and 32 in turn, with a fake clock that advances by
  random milliseconds and sometimes not at all, so that counters are
  exercised; after every operation `kvt_verify`, and after every
  transaction a from-scratch rebuild of the same entries in sorted order
  into a second, empty root, whose root hash and every branch node must
  equal the first's byte for byte; insertion-order independence, the same
  entries in two random orders giving one hash; gets, cursors and
  tombstones against the model; the diff iterator against the model's
  difference between two roots; forks with random edits on both sides
  merged both ways, equal root hashes after and the entries the model's
  last-writer-wins predicts; `KVT_E_CLOCK` after 65,535 transactions in
  one millisecond; the refusals; K1's crash copy.
- **`apps/kvt`**: the default store's root 0 as a tree, with the key the
  cell derives; a fork of it while empty as the second root; 1,000
  entries written into both in different orders, one root hash printed
  for both; then edits on both sides, a diff listed, a merge both ways,
  one hash again; `cell_time()` printed as a date, which should be the
  Mac's; `kvt_verify` throughout; the commit of the store with `SYNC`.
- **`apps/kvtbench`**: 10,000 small entries put into a tree and into a
  plain root, in one transaction and as transactions of their own; a get
  of a present key; `kvt_verify` of the 10,000; the root hash; two forks
  10 entries apart, their diff in time and in nodes visited, and the
  merge; the same 1,000 entries apart.

## 7) Acceptance

1. docs/store.md has "The tree" with every table of section 2 before
   `apps/kvt` first writes one.
2. `_build/kvttest` passes on every build under ASan and UBSan with every
   check of section 6, over at least four seeds per branch factor.
3. `apps/kvt`: one hash for the two orders; one hash after the merges;
   the printed time within a second of the Mac's clock; every verify
   passes.
4. docs/measurements.md has `apps/kvtbench`'s numbers with machine, host
   page size and nesting: a put into a tree against the map, in a batch
   and alone; a get; the verify; the diffs and merges 10 and 1,000
   entries apart with the nodes visited.
5. `apps/hello`, `apps/kv`, `apps/notes` and `apps/kvbench` unchanged.
6. `lib/kvt.c` allocates nothing, every table in it is static, every loop
   is bounded by a constant or the entries of a level, no function
   recurses, and the same source runs in the cell and on the Mac.

## 8) Order of work

1. docs/store.md's section; `SYS_OP_TIME` in `cell/sys.h`, `sv/main.c`
   (`time=`, `CLOCK_REALTIME`) and `tools/vzrun`, `cell_time()`;
   `kv_put2` and its test. Observable: a cell prints the Mac's time. Done
   2026-11-08: `apps/kv` prints the host's time within a second of the
   Mac's `date`; `vzrun` puts `time=` before the `--` of the command line
   it is given, and `sv` reads it with a loop of its own, since its option
   parser takes six digits and the time has thirteen. `kv_put2` is the
   same path as `kv_put` with the value in two parts; the model test puts
   half its values that way, split anywhere. `apps/hello` unchanged, at
   1,001,035 exits.
2. `lib/kvt.h` and `lib/kvt.c`: the encoding, the clock, `kvt_init`,
   `kvt_begin_write`, `kvt_put`, `kvt_del`, the re-chunk, `kvt_get`, the
   cursors, `kvt_root_hash`, `kvt_commit`, `kvt_verify`;
   `lib/test/kvt_test.c` with the model, the rebuild comparison and
   insertion-order independence; the `Makefile`. Observable: the test passes.
   Done 2026-11-08. The test's first run found the window of section 3.1
   one chunk short: when a key smaller than every other is written, the
   node that was the level's first changes parent, from the anchor to a
   node of its own, and its chunk was outside the window; so a window
   that starts at the level's first node now reaches one head further,
   and the start settles on the first node when the change is before it.
   `lib/sha256.c` gained an init, update and final, since a chunk's hash
   is over as many members as the chunk has. A write that fails inside
   the re-chunk aborts the transaction, since the tree would be wrong
   half way; `kvt_put_clocked` is the merge's and the rebuild's way in.
   Six seeds of 500 operations at branch factors 2, 4 and 32, trees to
   ten levels, every fifth transaction rebuilt and compared byte for
   byte, in 0.6 s under the sanitizers.
3. `kvt_diff_begin`, `kvt_diff_next`, `kvt_merge`; the convergence tests.
   Done 2026-11-08. The walk is a frame per level with two cursors and
   the span's end: at a branch level the two sides' nodes are merge-joined
   by key, a node both have with the same hash and the same extent is
   skipped, and otherwise a frame for the level below is pushed over the
   extent at hand, bounded by the other side's next node; at the leaves
   the two sides are merge-joined and each difference comes out. The
   merge takes the walk's state from its caller and reads `dst` as
   committed through a reader while the writer copies, as decision 14
   says. The test edits a fork and root 0 apart, on odd and even
   milliseconds so that no clock ties, checks the diff both ways and
   against an identical tree and an empty one, merges both ways to one
   root hash and the entries last writer wins predicts, and finds no
   difference left.
4. `apps/kvt`, `apps/kvtbench`, the measurements, AGENTS.md section 4.
   Done 2026-11-08. `cell_store_tree_key` derives the key and the replica
   id from the default store's id; the diff counts the nodes it visits for
   the bench. The numbers are in docs/measurements.md, "K2 step 4": a put
   into the tree is 8 µs in a batch, 42 times the map's, almost all of it
   the chunk hashes; a get 166 ns against 125; a diff of two forks 10
   entries apart visits 246 nodes of 11,400 in 20 µs; a merge is a put
   per winning entry. `apps/kvt` prints one hash for two orders, four
   differences after edits on both sides, and one hash after merging both
   ways, which the next boot finds; the host's time it prints is the
   Mac's to the second.

Each step builds and runs `apps/hello`. The new op in `cell/sys.h` and
the format section of docs/store.md are high blast radius and get human
review.

## 9) Decisions

Proposed 2026-11-08, from the K1 discussion and kvdb's design. What else
was considered is in parentheses.

1. **A layer over the map, kvdb's layering.** The tree is entries under a
   level byte; hashing stays off the read path and K1 is untouched. (The
   prolly tree as the primary index, Dolt's way: a hash lookup per page.
   A mode inside `lib/kv.c`: two concerns in one file.)
2. **One leaf layout, the full hash in every entry.** One layout to
   write, read, hash and verify, and a chunk's hash reads 32 bytes per
   member. (kvdb's compact leaf with one hash byte for values of 30 bytes
   or less: 31 bytes saved per small entry, the full hash recomputed in
   every chunk hash above it.)
3. **Keyed SHA-256 by prefix.** The key is for agreement on shape between
   replicas and against chosen boundaries; one hash per node does both.
   (BLAKE3, kvdb's: third-party code. HMAC: two hashes per node.)
4. **A 64-bit hybrid logical clock, 48 bits of milliseconds since
   2026-01-01 and a 16-bit counter, big-endian, one per transaction.** 557
   years of range, 65,535 transactions a millisecond, and byte order is
   clock order. (kvdb's seconds since its own epoch; nanoseconds, which
   leave no room for a counter.)
5. **Re-chunk after every operation.** The tree is right after every
   call, the root hash is read-your-writes, and the state carried is a
   key. (Re-chunking at commit over the union of changed keys: less
   hashing for a transaction of scattered writes, a list of dirty ranges
   to bound, and a tree that is wrong between a put and its commit.)
6. **Tombstones, no forget.** A deletion merges and syncs like a write.
   ("Delete and forget", kvdb's: the use is compacting old tombstones
   away, which no program needs yet.)
7. **The diff is an iterator; the merge is last-writer-wins by clock,
   ties by hash.** No function pointer crosses the library's boundary,
   and an app with another rule walks the diff itself. (A resolver
   callback, kvdb's: dynamic behavior in a Tier A library.)
8. **Merged entries keep their clocks.** Last writer wins converges over
   any number of replicas and relay paths only if clocks travel with
   entries, as kvdb's do.
9. **`SYS_OP_TIME`, and `vzrun` passes the launch time.** Time enters
   through the ring, and the Garden kernel has no clock of its own. (An
   RTC driver in the kernel: Virtualization.framework gives a Linux guest
   none that the kernel's tree knows how to read without more of the
   kernel than tinyconfig; the time in the boot info read against
   `CNTVCT_EL0`: no exit, and the leak docs/concurrency.md 5.2 names.)
10. **A branch factor of 32, per tree.** Four levels for a million
    entries and a 1 KiB chunk hash. (kvdb's default; 4, which the tests
    use to get deep trees from few entries.)
11. **A tree per root, marked by its meta entry; writes through `kvt_*`
    by convention.** A store may hold plain roots and trees; the map does
    not know which is which, and `kvt_verify` tells. (A flag in the K1
    root entry and a refusal in `kv_put`: K1 learning about K2.)
12. **The hash key and the replica id come from the embedder; the cell
    derives both from its store's space id.** `sv` made the id random
    and unguessable, there is no randomness op yet, and a fork copies the
    key with the meta entry, so forks agree without one. (A randomness
    op: docs/concurrency.md 5.2 wants one eventually; not for this.) K3
    found that two Gardens running one image share the store id, so the
    replica id mixes in the store's identity as well (docs/kvts.md
    decision 11); the key stays the id's alone, which is what makes
    their two stores one tree.
13. **`kv_put2` in K1**, a two-part value, so that a leaf of any size is
    written without a megabyte of scratch. (A `KVT_VALUE_MAX` of 64 KiB
    and a buffer: a limit the map does not have, for a buffer.)
14. **The diff reads two committed trees while the merge writes.** The
    writer's copy-on-write leaves the committed `dst` as it was, so the
    diff's cursors never go stale. (Collecting the differences first: a
    list to bound.)

K3, sync between Gardens, is specified in [docs/kvts.md](kvts.md).

Open: whether a tree should be the default store's shape from the start,
so that every program's data can merge, at tens of microseconds a put;
how K3 learns a tree's hash key on first contact, which is the meta
entry's to give; whether the inspector reads trees by their root hash.
