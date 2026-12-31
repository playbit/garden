# 2026-12-30, saving all that a named program can start, 10 ms a new save

A named start now waits until the program, its children, blobs and runtime
are on disk. That took a median 9.8 ms where a pin took 0.3 ms. A start
of an unchanged choice takes 1 to 1.3 ms. The store keeps one more small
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
| Under a new name, which saves it | 289 (223 to 673) | 9,761 (8,857 to 18,997) |
| Again, by its code hash | 558 (225 to 676) | 1,001 (686 to 1,935) |
| Again, by the hash its pin shows | 576 (506 to 741) | 1,348 (1,237 to 2,667) |
| First after a boot, by code hash | 1,379 (1,241 to 1,583) | 2,593 (2,265 to 3,251) |
| First after a boot, by the hash its pin shows | 1,362 (1,286 to 1,484) | 3,002 (2,816 to 3,801) |

- **The save is a `COMMIT` with `SYNC`.** A pin was written with the next
  commit, so a power loss could take it after the start was answered.
- **A start of what is saved checks its copies.** By the shown hash it reads
  each binary's header. By code it also reads the runtime, which this Garden
  never needs itself.
- **Peak memory.** Bedrock's resident peak was 108,920 to 109,236 KiB before
  and 108,904 to 109,260 after, in three boots each that ran, saved, started
  four times and collected. Its pool was 5,632 KiB before and 5,696 KiB
  after, the same in every boot. Init's binary grew by 15,776 bytes and its
  zeroed data by 13,161.
- **Collection.** Medians of 0.6 ms before and 0.9 ms after, for three
  binaries.

`tests/hello`, five alternating pairs: 1,103 (1,094 to 1,139) → 1,112
(1,103 to 1,147) ns synchronous, 5 → 5 ns batched.

M5 Max host and Garden VM as in [the usual machine](README.md#november-2026-mac-setups),
EL0 cells, with other work running on the Mac (load 10 to 15).
