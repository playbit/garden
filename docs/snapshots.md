# Snapshot windows and the root in the meta page

A snapshot window selects a committed revision at map time. Its
read-only grant can come and go. The replicator reads a tree's root
hash from the committed meta page.
[Pool rules](#2-the-pools-rules) · [Meta page format](store.md#the-meta-page-page-0)

## 1) The model

```mermaid
flowchart LR
  A["Reader A, block 17"] --> P["Pin on leaf 7"]
  B["Reader B, block 17"] --> P
  P -->|read and verify| R["Read-only frame, blue"]
  R -->|eviction drops both grants| P
  L["Live windows"] --> W["Writable frame, green"]
  W -->|spill| D["Private leaf"]
  D -->|commit| C["Committed leaf 8"]
  C -->|REVISION to each watching handle| B
```

A and B still read blue after the commit, including on a first access.
A remap selects green. The pin saves the v7 leaf pointer and the
[allocation bits it needs](persistent-memory.md#readers-and-publication).
The store can recycle unrelated pages, upper nodes and even the old
record independently of the pin.

## 2) The pool's rules

[Bedrock](../bedrock/space.c) serializes the following operations under
its lock. Block zero uses the sparse pool and later blocks use huge units.

- **Map.** Verify every selected leaf eagerly. A reader of the same
  Space, index and generation shares the pin. If that pin has a frame,
  grant it read-only during the map. Otherwise verify the leaf without
  taking a frame.
  An I/O error or lack of pin storage rolls back the entire range
  with `SYS_E_IO` or `SYS_E_FULL`.
- **Read.** On a fault, use the pin's frame or reload through its saved
  pointer and check hashes again. Never fall back to the current tree.
  A snapshot has no writable grant, even through a WRITE handle.
  A checked prepare can report a later read error or frame shortage.
  An unsatisfied ordinary fault ends the accessing cell.
- **Write.** Live windows use the Space's working block. A snapshot
  has a separate cache entry, so both can be resident at once.
  A first store may take a disposable shadow for the commit diff.
  No window maps a shadow.
- **Evict.** Prefer shadows, then reloadable frames of either view,
  then dirty frames. Revoke every grant on the victim. A stopped VM
  settles deferred revokes before resuming. The pin survives without
  a grant and reloads on demand.
- **Commit.** Publish live edits and discard the diff shadows. Deliver
  one `REVISION` per watching handle, including handles with no grants.
  Eviction, discard and abandonment leave the selected revision alone.
- **Close.** Release the grant if present and return a clean frame when
  its last mapping leaves. The last window for a pin drops its holds
  without reading storage. Reuse also requires a durable release.

## 3) The root in the meta page

A root entry of the key-value store's meta page (docs/store.md, "The
meta page, page 0") grows from 16 to 48 bytes:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | page | the tree's root page, 0 for an empty tree |
| 4 | 4 | flags | bit 0 TREE: the root is a tree of docs/kvt.md, and `hash` is its root hash; other bits zero |
| 8 | 8 | txn | the transaction that last committed this root; 0 when the entry is unused |
| 16 | 32 | hash | with TREE, the tree's root hash as its last committer wrote it, zero for an empty tree; else zero |

The 16 entries are at 64 to 832, and the page is zero from 832. The meta
page's `version` is 2; a store at version 1 is refused by `kv_open` with
`KV_E_FORMAT`, there being no data in one anyone keeps (docs/revisions.md
decision 6 and the rule behind it).

`kvt_commit` computes the top hash as `kvt_root_hash` does, a seek and a
step on the writer's transaction, and hands it to `kv` with the flag;
`kv_commit` writes it into the entry with the page and the transaction.
A fork copies the flag and the hash with the page; a root set from
another copies them; a dropped root clears them; a compaction keeps them.
A plain `kv` transaction on a root leaves the flag and the hash as they
were, which is right only for a root that is no tree: `kvt` is the one
writer of a tree root, as docs/kvt.md 1 says, and `kvt_verify` reports a
tree root whose entry's hash is not its top hash.

`kv_root_hash(page0, root, flags, hash)`: from the bytes of a meta page,
without opening the store, the flag and the hash of a root: for a reader
that has the page and nothing else.

## 4) The replicator

[Raw discovery](kvr.md#discover-committed-stores) snapshots block zero
only while reading a changed Space. Close the handle to release its
window and revision pin. The selected account keeps a block-zero
watch. On `REVISION`, map through a fresh handle
before closing the old watch. Keep the old watch if the map fails.
A concurrent commit can notify the new handle and cause another remap.
`kv_root_hash` reads the committed root from this page alone. A session
that needs the tree maps the whole store at one revision. A pull records
the remote root it actually pulled, since a hint can arrive mid-session.

## 5) Checks

- [The ring model](bedrock_plan.md) shares a snapshot frame between
  cells, evicts both grants during a deferred revoke and checks that a
  cold window still receives its event and reloads its original bytes.
- `tests/revision` with `tests/revreader` checks ten committed rounds,
  a writer closing and reopening its handle, and the final fault on a
  snapshot store. The reader [times mapping and first reads](measurements/revision-latency.md#map-through-first-access)
  of one and 32 blocks.
- [Pressure](../tests/pressure.c) keeps two snapshots larger than the
  2 GiB guest's huge pool across publication. [The store model](../lib/test/ostore_test.c)
  checks physical reachability through deletion, growth and power cuts.
- [Replication](kvr.md#8-acceptance) checks convergence and updates
  through live owners. The KV and KVT models check root hashes through
  forks, root sets, drops and compaction.
