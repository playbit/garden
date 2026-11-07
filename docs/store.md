# The store on disk: format version 1

This is the compatibility contract for `_build/store.img` and for any block
device `sv` keeps a store on. AGENTS.md's rule that superseded unreleased
shapes are deleted stops at this file: once a person has kept data in a
store, a change to anything below gets a new format version and a written
way to read the old one. docs/m2.md section 2 says why the layout is what
it is; this file says only what it is. `sv/store.c` writes everything here
but the heap header, which the cell runtime writes.

All integers are little-endian. Sizes are bytes unless the name says
otherwise. A hash is SHA-256, 32 bytes.

## The device

The device is divided into **extents** of 2,097,152 bytes (2 MiB),
numbered from 0 at byte 0. Extent 0 holds the metadata below. Extents 1 to
8192 hold revisions. A device must hold at least 8193 extents, which is
17,181,966,336 bytes; bytes beyond that are not used. `sv` refuses a
smaller device.

## Extent 0: the metadata

| offset | size | what |
|---|---|---|
| 0 | 4,096 | superblock A |
| 4,096 | 4,096 | superblock B |
| 262,144 | 540,672 | table slot 0 |
| 1,048,576 | 540,672 | table slot 1 |

Everything else in extent 0 is zero.

### The superblock

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNSTOR`, which is the integer `0x524F54534E445247` |
| 8 | 8 | version | 1 |
| 16 | 8 | generation | the store's generation: greater than the previous flush's whenever anything changed, at least 1 |
| 24 | 8 | table_slot | 0 or 1: the table slot this superblock names |
| 32 | 8 | spaces | space entries in use in that slot, 0 to 256 |
| 40 | 8 | blocks | block entries in use in that slot, 0 to 4,096 |
| 48 | 32 | table_hash | the hash of the 540,672 bytes of that table slot |
| 80 | 32 | hash | the hash of this superblock's 4,096 bytes with these 32 zero |
| 112 | 3,984 | | zero |

A superblock **verifies** when its magic and version are these, its hash
matches, and every field is in its range. The two copies are written in
turn: a flush writes the copy that is not current, so one copy is always
whole.

### The table

A table slot is 256 space entries of 64 bytes followed by 4,096 block
entries of 128 bytes, 540,672 bytes in all, hashed whole. The first
`spaces` space entries and the first `blocks` block entries are in use;
the rest are zero. Every space `sv` knows is written, including one that
has no revision yet.

A space entry:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 16 | id | the space's id, 128 bits, never zero |
| 16 | 8 | flags | bit 0: synced, which nothing reads in version 1; other bits zero |
| 24 | 8 | blocks | the space's size in blocks, at least 1 |
| 32 | 8 | generation | the transaction that last changed any of its blocks, 0 for none |
| 40 | 24 | | zero |

A block entry, one per block that has a revision:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 4 | space | the index of the space's entry, below `spaces` |
| 4 | 4 | index | the block's number in its space, below that space's `blocks` |
| 8 | 8 | generation | the transaction that wrote the current revision |
| 16 | 8 | parent_generation | the transaction that wrote the parent revision, 0 for none |
| 24 | 4 | extent | the current revision's extent, 1 to 8192 |
| 28 | 4 | parent_extent | the parent revision's extent, 1 to 8192, or 0 for none |
| 32 | 32 | hash | the hash of the current revision's 2,097,152 bytes |
| 64 | 32 | parent_hash | the hash of the parent revision's bytes, zero when there is none |
| 96 | 32 | | zero |

No two block entries name the same space and index. A block of a space
with no entry has no revision and reads as zero.

## Extents 1 to 8192: revisions

A revision is the 2,097,152 bytes of one block's content, with no header,
at the extent its block entry names. An extent is **in use** when any block
entry names it as `extent` or `parent_extent`; several entries may, since a
forked space shares its parent's revisions. Every other extent is free and
its content means nothing.

## Reading

1. Read both superblocks. If both are all zero the device is empty and
   `sv` formats it. Otherwise keep the copies that verify; if neither does,
   refuse.
2. Of the copies that verify, take the one with the higher generation, A
   on a tie. Read the table slot it names and check `table_hash`. If the
   check fails, take the other copy, if it verifies and its table does;
   otherwise refuse.
3. Every entry must be in range as the tables above say, or the store is
   refused as corrupt.
4. A revision is checked against its entry's hash when it is first read. One
   that fails is reported and its parent is used; a block whose two
   revisions both fail cannot be mapped.

`sv` never repairs a store in place and never formats a device that is not
all zero.

## Writing

Formatting writes table slot 0 with no entries, then both superblock copies
at generation 1, naming slot 0.

A **flush** makes the transactions and table changes since the last one
durable, in this order: the table to the slot the current superblock does
not name; `fsync`; the superblock to the copy that is not current, naming
that slot and the new generation; `fsync`. Every transaction takes the
next generation when it starts; a flush of table changes with no
transaction takes the next one itself, so that two superblocks at one
generation always name the same content. An extent in use by the superblock on disk is
never overwritten; an extent that stops being in use is written again only
after the flush that made it stop.

## The heap header

The first 64 bytes of block 0 of a space used as a cell's heap are written
by the cell runtime, not by `sv`:

| offset | size | field | contents |
|---|---|---|---|
| 0 | 8 | magic | the bytes `GRDNHEAP`, which is the integer `0x504145484E445247` |
| 8 | 8 | version | 1 |
| 16 | 8 | used | the next free offset from the heap's base, at least 64 |
| 24 | 8 | root | the root record's offset from the base, 0 for none |
| 32 | 32 | | zero |
