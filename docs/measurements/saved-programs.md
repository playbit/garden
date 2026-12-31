# 2026-12-30, saving all that a named program can start, 10 ms a new save

A named start now waits until the program, its children, blobs and runtime
are on disk. That took a median 9.3 ms where a pin took 0.4 ms. A start
of an unchanged choice takes 1 to 2.5 ms. The store keeps one more small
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
| Under a new name, which saves it | 393 (276 to 707) | 9,347 (8,267 to 18,733) |
| Again, by its code hash | 679 (258 to 887) | 941 (646 to 1,101) |
| Again, by the hash its pin shows | 678 (595 to 822) | 2,459 (1,432 to 4,129) |
| First after a boot, by code hash | 1,725 (1,617 to 2,011) | 2,918 (2,506 to 3,327) |
| First after a boot, by the hash its pin shows | 1,720 (1,590 to 1,990) | 3,561 (2,943 to 4,390) |

- **The save is a `COMMIT` with `SYNC`.** A pin was written with the next
  commit, so a power loss could take it after the start was answered.
- **A start by the shown hash checks that every part has its own copy.** It
  opens the record and reads each binary's header.
- **Peak memory.** Bedrock's resident peak was 108,920 to 109,236 KiB before
  and 108,884 to 109,224 after, in three and six boots that ran, saved, started
  four times and collected. Its pool was 5,632 KiB before and 5,696 KiB
  after, the same in every boot. Init's binary grew by 15,168 bytes and its
  zeroed data by 13,161.
- **Collection.** Medians of 0.8 ms before and 1.5 ms after, for three
  binaries.

`tests/hello`, five alternating pairs: 1,166 (1,160 to 1,191) → 1,159
(1,153 to 1,177) ns synchronous, 6 → 6 ns batched.

M5 Max host and Garden VM as in [the usual machine](README.md#november-2026-mac-setups),
EL0 cells, with other work running on the Mac (load 12 to 13).
