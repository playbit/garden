# 2026-12-09, a Space capability's charge follows its holder, objects and time

A Space object was charged to the slot whose cell made it, for as long as
any cell held a capability to it. A body that a client mapped whole was
charged to `sys.fs`'s slot. With the change, a Space object is `sv`'s.
Each capability to it is charged to the share of the cell that holds it,
or to the sender's share while a message carries it. This entry counts
who is charged and times `tests/hello` and `tests.fsmap` before and
after.
[Objects of a mapping](../file_system.md#mapping-a-whole-body) · [Benchmark](../../src/tests/fs_map.g) · [Whole-body map, Dec 8](blob-map.md)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, `driver_async_probe=virtio-pci`
on the kernel line and a 1 GiB disk. Other sessions' builds and VMs
shared the Mac. Its load average was 4.3 over one minute and 14 to 19
over five and fifteen during the series.

## The builds and the boots

- **Before**: `main` at ff2622c2, with #108's map merged.
- **After**: this change on the same commit.

Both used one kernel. Each build's initramfs was frozen before the series
began. Five rounds ran turn and turn about, 20 of 20 complete. A round
booted `tests/hello` and then `tests.fsmap` on the before build, and
then both on the after build. Each hello boot had a new empty disk. Each
`tests.fsmap` boot had a fresh clone of one disk written once by the
before build. `sv` was unpatched in these boots.

## tests/hello

Medians of five boots, with the least and the most.

| | Before | After |
|---|---|---|
| Synchronous NOP, per round trip | 1.133 µs (1.125–1.142) | 1.120 µs (1.116–1.151) |
| Batched NOP, per op | 5 ns (5–5) | 5 ns (5–6) |

Hello sends no capabilities. The change touches its path only by a loop
over a send's attachments, which hello does not make.

## tests.fsmap

Microseconds, the median of five boots with the least and the most. The
workload is [the Dec 8 entry's](blob-map.md#the-workload): one cell pins
and maps a 36,174,296-byte body of three extents, reads it, and a second
cell does the same while the first holds its mapping.

| Step | Before | After |
|---|---|---|
| First cell: pin | 258 (185–266) | 240 (159–280) |
| First cell: map | 81 (79–91) | 82 (77–90) |
| First cell: read 256 KiB in two places | 3,682 (3,360–4,157) | 3,618 (3,555–4,279) |
| First cell: read 4 KiB in 64 places | 21,753 (20,414–24,488) | 21,705 (21,441–24,003) |
| First cell: the 64 places again | 181 (174–190) | 180 (172–185) |
| Second cell: pin | 133 (99–275) | 125 (107–211) |
| Second cell: map | 126 (109–143) | 131 (121–155) |
| Second cell: read 256 KiB in two places | 182 (173–195) | 179 (173–201) |
| Second cell: read 4 KiB in 64 places | 277 (270–295) | 289 (269–295) |
| Second cell: the 64 places again | 166 (160–176) | 168 (160–173) |

Sums taken boot by boot, then the median of the five:

| From nothing to | Before | After |
|---|---|---|
| First cell has read 256 KiB in two places | 4,019 (3,715–4,503) | 3,980 (3,855–4,528) |
| First cell has read from every block | 26,057 (24,433–28,991) | 26,170 (25,577–27,983) |
| Second cell has read 256 KiB in two places | 471 (381–583) | 459 (416–520) |

The two builds are within each other's spread at every step. These are
faster than the Dec 8 entry's figures for the same build, 375 µs then
for the first pin and 6.0 ms to the first 256 KiB, because the Mac's
load was 20 to 25 then.

## Objects

A slot may hold 128 objects (`SYS_OBJECTS_SHARE`). One more boot of each
build used an `sv` that prints each slot's count after every line the
test prints. The patch is #108's and is not in the tree. Slot 0 is
`sys.fs`'s, slot 1 the test's and its spawned second cell's, and slot 11
init's.

| After the step | Before: `sys.fs` / test | After: `sys.fs` / test |
|---|---|---|
| Start | 1 / 4 | 2 / 4 |
| First pin | 2 / 4 | 3 / 4 |
| First map | 2 / 7 | 3 / 8 |
| Second pin, with the second cell's spawn | 2 / 11 | 3 / 12 |
| Second map | 2 / 17 | 3 / 22 |

`sys.fs` starts with one object more. Its archive's Space capability was
init's object before the change, and is charged to `sys.fs` now that
init has moved it there. Init's slot holds 4 where it held 5. A pin adds
one to `sys.fs`'s slot in both builds: before, the record's Space object;
after, `sys.fs`'s handle to it. That handle is held while the pin is.
After the change, a map leaves nothing in `sys.fs`'s slot. The handle in its reply is `sys.fs`'s only until the client takes the reply.

The first map adds 4 to the test's slot where it added 3: the client's
handle to the record's Space, and one for each of the three extents.
Before the change the record's object was `sys.fs`'s, and the extents'
objects were made by the first map and shared by the second. The second
map now adds 10 where it added 6. The second cell pays for its own four
handles, though the spaces are the ones the first cell maps. This is the
debt [the design](../file_system.md#mapping-a-whole-body) names: two
handles to one space cost two objects.

## 128 bodies

The scratch test of the Dec 8 entry, run once on each build: one spawned
cell maps 64-byte bodies, each a different file, and holds the
mappings. The test is not in the tree.

| | Before | After |
|---|---|---|
| Bodies mapped when the test stopped | 128 | 114 |
| What refused the next | the seal of file 128, `Full` | the map of file 114, `Full` |
| `sys.fs`'s objects then | 128 | 2 |
| The test's objects then | 10 | 128 |
| Seals while the mapping cell held its bodies | refused from the 129th | `Ok` |
| First seal once the mapping cell ended | `Full` | `Ok` |

Before the change, every body mapped kept one of `sys.fs`'s 128 objects
until the mapping cell ended. With the change, `sys.fs`'s count stayed at
1 to 2. The mapping cell's slot reached its own 128: 114 bodies and the
14 objects its cells held besides. Its map was then refused with `Full`.
Once the mapping cell had ended, the test's slot held 7: the charges of
its handles went with it. Every cell exited 0 in both runs.

## What this does not show

A send that carries Space capabilities pays for them and the receiver's
take repays. No benchmark here times that path with capabilities
attached. `tests.ping` and the request/reply benchmarks send none and
were not run. The scenarios of `sv/test/ring_test.c` and the model of
`sv/test/cap_test.c` check the counts, not the time.
