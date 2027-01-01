# 2026-12-30, saving all that a named program can start, 10 ms a new save

A named start now waits until the program, its children, blobs and runtime
are on disk. That took a median 9.9 ms where a pin took 0.4 ms. A start
of an unchanged choice takes 2 to 2.5 ms, up from 0.7. The store keeps one more small
binary and a record, and a second copy of a new build until a collection.
No later boot needs a compiler to find a child.

## What is kept

Album starts an encoder of its own. I saved it from a draft, discarded the
draft, collected and started it on a boot with another compiler, then
offline ([the test](../running.md#saved-programs-after-an-update)).

| | f9309a64a | This change |
|---|---|---|
| Album offline after the update and a collection | `album without encoder` | `album 60`, as saved |
| Kept for it, binaries | the entry alone after the update | 3: Album, its encoder and the runtime |
| Kept bytes, same compiler | 205,320 | 206,023, and a record of 1,280 |
| Until the next collection | the same | 205,320 more |
| After its release and a collection | nothing | nothing |

The 703 bytes are the runtime that Bedrock embeds, shared by every saved
program. The build's own entry of each binary stays beside the saved copy
for an older Garden. It goes at the first collection after the program
has stopped, unless a pin by hash or a boot slot also leads to it. A hundred
edits of one program left 202 copies, where a pin left 100.

## What it costs

Album with its encoder, already compiled. Eight boots of each build in
alternating order, eight starts of each kind a boot. Microseconds as
`garden start` reports them, median and range.

| Start | f9309a64a | This change |
|---|---:|---:|
| Under a new name, which saves it | 435 (281 to 759) | 9,862 (9,089 to 20,352) |
| Again, by its code hash | 750 (293 to 982) | 1,969 (1,537 to 3,521) |
| Again, by the hash its pin shows | 738 (606 to 992) | 2,455 (1,426 to 3,975) |
| First after a boot, by code hash | 1,726 (1,573 to 2,219) | 3,773 (3,132 to 4,141) |
| First after a boot, by the hash its pin shows | 1,733 (1,401 to 1,936) | 3,432 (2,538 to 4,261) |

- **The save is a `COMMIT` with `SYNC`.** A pin was written with the next
  commit, so a power loss could take it after the start was answered.
- **A start of what is saved checks its copies.** By the shown hash it reads
  each binary's header. By code it hashes every part, 206 KB here, so that a
  save never answers for a damaged copy. A larger program takes longer.
- **Peak memory.** Bedrock's resident peak was 108,920 to 109,236 KiB before
  and 108,876 to 109,384 after, in 3 and 15 boots that ran, saved, started
  four times and collected. Its pool was 5,632 KiB before and 5,696 KiB
  after, the same in every boot. Init's binary grew by 15,984 bytes and its
  zeroed data by 13,161.
- **Collection.** Medians of 0.8 ms before and 1.7 ms after, for three
  binaries.

`tests/hello`, five alternating pairs: 1,141 (1,134 to 1,156) → 1,145
(1,134 to 1,154) ns synchronous, 5 → 6 ns batched.

M5 Max host and Garden VM as in [the usual machine](README.md#november-2026-mac-setups),
EL0 cells, with other work running on the Mac (load 10 to 16).
