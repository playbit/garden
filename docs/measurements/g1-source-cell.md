# 2026-11-13, G1, the source cell: its operations through the port, the import of the tree, its memory, two Gardens meeting

G1's numbers (docs/source_plan.md): a put and a check of one definition
in the cell, the import of the tree through the port, the cell's memory
at its peak, and the time two linked Gardens take to meet. The source
cell is `apps/source.c`, lang's graph and compiler on the cell's default
store, reached through the agent port and the gateway (cell/source.h).

The usual machine (docs/measurements/README.md); the Garden image on
main with a cell's RAM of 1 GiB (docs/measurements/cell-ram-1g.md) and
the frame fields of docs/measurements/lang-frame-fields.md; every boot
`offscreen=1 incognito=1`, a fresh store each time. The Mac shared, the
load average 2.5 to 3.7. `src/` was 52 files and 225,154 bytes, 808
definitions and 31 programs.

## The operations, through the port

Each a `garden src` command on the Mac, timed around the process from
outside: the Swift program's start, its connection, the record to the
gateway, the Channel to the source cell and back, and the operation. A
boot with the gateway and the source cell, then each operation in the
order below, three boots.

| Operation | Time |
|---|---|
| `sessions`, `log`: a read of the store, the first after the boot | 10 to 13 ms; 15.5 to 16.4 |
| `open` | 21.8 to 22.7 ms |
| `put` of one definition into a namespace of `src/` | 30 to 36 ms |
| `check` of the tree | 48 to 55 ms |
| `commit` of the session, which is that check and its writes, the store committed with `SYNC` | 60.6 to 61.0 ms |
| `export` of `src/`, 52 files | 27 to 28 ms |
| `import` of `src/`, the loop: `sessions`, `open`, the files in one `IMPORT`, `commit`, `export` | 163 to 168 ms |

A read is the floor, about 11 ms, which is `garden`'s and the port's. A
put is about 20 ms past it, most of it the tree read whole and written
again (docs/source.md 4); the check about 40 ms past it, as `lang check
src` takes on the Mac at `-O2`, 40 ms, for the same tree. So the cell
runs lang's graph about as fast as the Mac does, as the trial before G1
found for the compiler alone (docs/measurements/lang-in-a-cell.md is on
the branch `spike/lang-in-cell`). The import of the tree through the
port is the loop's 165 ms less a commit's 61, an export's 28, an open's
22 and a read's 11: about 45 ms for the `IMPORT` of 225 KiB, its record
reassembled by the gateway, copied to the transfer object, and the tree
read and written as the cell's own.

## The cell's memory at its peak

The guest's `MemAvailable` at the halt, which `sv` printed by a line that
is not in the tree, as docs/measurements/cell-ram-small-pages.md measured
a cell: a boot of the gateway alone; of the gateway and the source cell,
idle; and of both after an import of `src/`, five puts each followed by a
check, a commit, a hash and an export. Three rounds, each its three
boots turn and turn about.

| Round | Gateway alone | Gateway and an idle source cell | After the work |
|---|---|---|---|
| 1 | 1,924,184 KiB | 1,919,412 | 1,838,856 |
| 2 | 1,923,420 | 1,919,648 | 1,850,648 |
| 3 | 1,928,028 | 1,919,160 | 1,839,360 |

An idle source cell is 4 to 9 MiB, and after the work it holds 71 to 87
MiB, against the gateway alone in the same round. Of that the store's
blocks are 0.7 MiB and its Memory objects, the reply object and the
gateway's transfer object among them, 2.9 MiB (`sv`'s pool and objects
lines at the halt). The rest is the cell's RAM. The graph's work is 118
MiB of `.bss`, of which a run writes 7 to 12 MiB, by the trial's count;
the source cell runs in a line's slot, on 2 MiB pages throughout
(`sv/cell.c`, `CELL_HUGE_SLOTS`), so the host backs a table a block of 2
MiB at a time, from its first touch.

## Two Gardens meeting

Acceptance 4 of docs/source.md 12: two instances, each with a gateway,
a replicator and a source cell, joined by `garden link`. One imports
`src/`; the other's `main` was the same commit at the first look after
the import returned, 73 ms after it. Each then committed a definition
into `tests.hello` at once, before either had the other's commit; each
source cell's meet made the same automatic merge commit, which both
consoles printed, and both heads were that commit at the first look
after the two commits returned, 32 ms after them. The looks are `garden
src log`, about 11 ms each, so these are bounds, not the time of the
meet itself.

## Not measured

The cell's operations without the port and `garden`'s start, which a
clock inside the cell would give. A tree larger than `src/`, and the
compaction of a store past four blocks, which an import of `src/` does
not reach. A merge with conflicts through the meet. Small pages for the
source cell's RAM, which would back what a run writes and not the blocks
it touches, at the cost of a fault a page. The Pi.
