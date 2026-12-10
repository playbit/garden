# 2026-12-09, a store blob mapped at a cell's first use, a spawn and a first read

Every cell of a G program mapped all of the program's store blobs at its
start, each cell it spawned too: for each blob an `ASSET_OPEN`, a read of
the record's manifest, and for a blob past 16 MiB a Memory object for its
extents' ids, all objects of the spawner's slot. A cell now maps a store
blob at its first use of the constant. This entry runs a program whose
spawned cells `main` cannot start, and times a spawn and a first read in
a program of 20 store blobs, before and after.
[Blob constants in G](../file_system.md#blob-constants-in-g) · [Test](../../tests/resource-start.py)

The [usual machine](README.md#the-usual-machine): M5 Max host, macOS
27.2, Garden VM with EL0 cells, four vCPUs, 2,048 MiB, with
`driver_async_probe=virtio-pci` on the kernel line. The Mac was shared
with other sessions: its one-minute load average was 24 to 40 during the
spawn runs and 16 during `tests/hello`.

## The workload

`main` is a4e0336c, the change's base, and the change c787e1cb, each
built whole and booted turn and turn about, two boots each. A boot runs
the gateway, the source cell and `sys.fs` as a named instance, offscreen,
puts 20 blobs of 512 KiB and 16 of 16 MiB and a byte with
`garden blob put`, and imports a source tree with two programs, built in
the instance with that build's runtime:

- `spread.main` names the 16 large blobs and spawns 8 cells, alive at
  once, each reading both ends of one of them.
- `spawntime.main` names the 20 small blobs. It spawns 21 cells one after
  another that read none, then 21 that each read both ends of one, and
  waits for each to end. It times each spawn with `cpuTicks` from before
  `spawn cell` to its return, leaving out the first of each 21. Each
  cell that reads a blob times that first read, which on `main` loads
  the blob's block and with the change maps the blob too.

`spawntime.main` is loaded ten times a boot with `garden load`, whose
figure is the start, from the request to the cell's first instruction.

## Spawned cells that read a blob each

| | First boot | Second boot |
|---|---|---|
| `main` | a spawned cell ends in its start with `SYS_E_FULL`, the spawner on its `assert` | the same |
| The change | 8 cells read, `spread.main` exits 0 | the same |

On `main` each spawned cell's start maps all 16 blobs, a Memory object
of the spawner's slot for each blob's extent ids, before it reads
anything: the sixth cell spawned finds the slot full. With the change
each takes the objects of the one blob it reads.

## A spawn and a first read, 20 store blobs

Medians of ten loads, each load's figure the mean of 20 spawns or the
median of 21 first reads, the range of the ten in parentheses.

| | Boot | Spawn, reads none | Spawn, reads one | First read | Start |
|---|---|---|---|---|---|
| `main` | 1 | 4.14 ms (1.94–6.03) | 3.86 ms (1.90–8.36) | 87 µs (83–91) | 7.9 ms (6.7–21.2) |
| The change | 1 | 0.60 ms (0.57–0.71) | 0.75 ms (0.64–0.96) | 186 µs (168–224) | 7.5 ms (6.9–10.1) |
| `main` | 2 | 1.65 ms (1.60–2.27) | 1.76 ms (1.68–1.84) | 81 µs (77–85) | 5.8 ms (5.4–11.3) |
| The change | 2 | 0.45 ms (0.35–0.93) | 0.50 ms (0.36–0.82) | 158 µs (152–169) | 5.5 ms (5.3–15.8) |

`main`'s first boot fell in a busy spell: its first five loads took 4 to
6 ms a spawn, its last five 1.9 to 2.2. A spawn on `main` waited for the
new cell to map 20 blobs, about 60 µs each by the second boots' figures,
whether the cell read them or not. With the change a spawn costs what it
costs in a program with no store blob, and the cell pays at its first use
for the blobs it uses: its first read takes 77 to 105 µs more, the map,
than `main`'s, which loaded only the block. A cell that reads every blob
of such a program pays about as much as before, spread over its reads.
The start does not move: on both a cell maps its blobs after its first
instruction.

## tests/hello

Six pairs, `main` first in the first three and the change first in the
last three, synchronous NOP and batched NOP:

| Pair | `main` | The change |
|---|---|---|
| 1 | 1.192 µs / 5 ns | 1.205 µs / 5 ns |
| 2 | 1.196 µs / 5 ns | 1.202 µs / 5 ns |
| 3 | 1.190 µs / 5 ns | 1.211 µs / 5 ns |
| 4 | 1.275 µs / 6 ns | 1.269 µs / 7 ns |
| 5 | 1.352 µs / 7 ns | 1.293 µs / 6 ns |
| 6 | 1.578 µs / 7 ns | 1.470 µs / 7 ns |

Medians 1.236 µs on `main` and 1.240 µs with the change. In each pair the
second boot was the slower, whichever build it was, and the Mac grew
busier through the last three. The two `hello.bin` differ only where two
variables of `cell/space.c` that hello never touches swapped places in
`.bss`.
