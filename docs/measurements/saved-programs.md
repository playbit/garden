# 2026-12-30, saving all that a named program can start, 10 ms a new save

A named start now waits until the program, its children, blobs and runtime
are on disk. That took a median 10.6 ms where a pin took 0.8 ms. A start
of an unchanged choice stays near 1 ms. The store keeps one more small
binary and a record. No later boot needs a compiler to find a child.

## What is kept

Album starts an encoder of its own. I saved it from a draft, discarded the
draft, collected and started it on a boot with another compiler, then
offline ([the test](../running.md#saved-programs-after-an-update)).

| | f9309a64a | This change |
|---|---|---|
| Album offline after the update and a collection | `album without encoder` | `album 60`, as saved |
| Kept for it, binaries | the entry alone after the update | 3: Album, its encoder and the runtime |
| Kept bytes, same compiler | 205,592 | 206,295, and a record of 1,280 |
| After its release and a collection | nothing | nothing |

The 703 bytes are the runtime that Bedrock embeds, shared by every saved
program. While a pin from before this change reaches compiled rows, each
saved binary has a second copy, 205,592 bytes for this Album, which the
collection after that pin's release frees.

## What it costs

Album with its encoder, already compiled. Five boots of each build in
alternating order, eight starts of each kind a boot. Microseconds as
`garden start` reports them, median and range.

| Start | f9309a64a | This change |
|---|---:|---:|
| Under a new name, which saves it | 768 (332 to 4,142) | 10,589 (8,905 to 64,189) |
| Again, by its code hash | 866 (425 to 2,747) | 1,087 (561 to 5,504) |
| Again, by the hash its pin shows | 885 (764 to 3,330) | 1,648 (1,307 to 2,988) |
| First after a boot, by code hash | 2,020 (1,819 to 2,601) | 2,276 (2,074 to 4,272) |
| First after a boot, by the hash its pin shows | 2,512 (2,029 to 4,499) | 3,048 (2,638 to 3,506) |

- **The save is a `COMMIT` with `SYNC`.** A pin was written with the next
  commit, so a power loss could take it after the start was answered.
- **Peak memory.** Bedrock's resident peak was 108,920 to 109,236 KiB before
  and 109,088 to 109,220 after, in three boots each that ran, saved, started
  four times and collected. Its pool was 5,632 KiB before and 5,696 KiB
  after, the same in every boot. Init's binary grew by 15,952 bytes and its
  zeroed data by 13,168.
- **No claim on collection time.** Medians of 1.5 ms before and 1.0 ms
  after come from three binaries on a busy Mac.

`tests/hello`, five alternating pairs: 1,248 (1,224 to 1,260) → 1,234
(1,214 to 1,274) ns synchronous, 7 → 7 ns batched.

M5 Max host and Garden VM as in [the usual machine](README.md#november-2026-mac-setups),
EL0 cells, with other work running on the Mac (load 18 to 38). The change also had Home's holds in it, a later step
that no start here uses.
