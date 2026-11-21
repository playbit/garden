# Blobs: large bytes that never change

Status: not designed and not built. Garden has no blobs for now. This
document holds the questions a design has to answer, so that they are
not found again from nothing. Nothing else waits on them: persistent
roots (docs/lang.md 3) and persistent memory bounded by storage
(docs/project.md, item 10) need no blob.

## What a blob would be

Bytes that are written once and never changed, named by a hash of their
content: a photo, a video, a recording. Bytes that never change cannot
conflict between a person's machines, so a blob needs no merge
(docs/concurrency.md 5.1), and its hash can be its name where a
persistent root's cannot, since a root's content changes. Blobs are
where most of a large Garden's bytes would be, and so where a machine
that holds part of the whole decides which part.

A table entry or a record would name a blob by its hash and its size.
In the app language that is to be a `slice` past a threshold
(docs/lang.md 3, "Slices"): a slice's elements are written once, so
their hash can name them, and the 16 bytes of a slice keep a case free
for it. Until a blob exists, large bytes are a root of their own that is
an object, on one machine.

## What Garden has that is close

- The binary cache (docs/store.md; docs/source.md 9): binaries kept by the
  SHA-256 of their bytes in init's store, with pins and a collect.
- A space's revisions: each block is named by a hash of its 512 page
  hashes (docs/revisions.md), so a block can be fetched and checked
  alone.
- The source graph's objects (docs/source.md 4): each immutable, named
  by the SHA-256 of its bytes and hashed when it is read, at most a
  megabyte, one value of a tree. The vision has a leaf of a global
  source graph be such a blob that anyone with its hash can read
  (docs/project.md, "The vision"), which asks questions 1, 3 and 7 of
  source as much as of a photo.
- The sync (docs/kvts.md) carries a tree's entries between Gardens.
  Nothing carries bytes by hash.

## Open questions

For bounded G source objects, the [sharing design](sharing.md#follow-one-hash)
chooses whole-object verification, root pins and a replica-local cache.
The questions below still apply to general blobs such as large media.

1. **Is a blob a new kind of object?** The binary cache is a store of
   bytes by hash already. A blob store could be that, made general, or
   a space no one may write after it is sealed.
2. **What is hashed?** A hash over the whole content means reading all
   of a terabyte to check any of it. A hash over the hashes of its
   blocks lets a range be fetched and checked alone.
3. **What keeps a blob?** An entry that names it, which needs a field
   type the store can find in a value, or pins as the binary cache has.
4. **Whole or by range?** An opened persistent object is on the local
   drive whole. A 4 GB video on a machine with 8 GB of storage needs
   ranges.
5. **How is it read?** Mapped as a read-only `view byte`, where a load
   can wait on the network, or through a call that fetches a range and
   can refuse.
6. **How is a large one made?** Small bytes can be stored in one call.
   A recording needs something writable that is sealed at its end,
   which could be an `obj T` (docs/lang.md 3).
7. **When may the local copy go?** Once another machine holds it, which
   a machine has to know, and what happens when the only holder is
   gone.
