# 2026-11-13, the store under `sv` on a device of 64 GiB, and on one of 100

`sv` takes a device of up to 64 GiB since the store's limits were
lifted (docs/store_plan.md 9; docs/measurements/store-limits.md, which
booted images of 16 GiB only). Here it runs on the largest it takes and
on a larger one.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework. The build is da8eb7d, the head that
rsms/garden#183 merged; main has it as fa0f894. One build, no before:
main before it refuses the size. Other sessions' VMs on the Mac
throughout, and busier than for that entry: ten opens of a store of
16 GiB with 2 to 19 objects took 6.4 to 12.4 ms in this sitting, the
median 9.7, where that entry has 6.5 to 6.9.

A sparse image of 64 GiB, formatted by the first boot, then the 55
boots of the store's tests that AGENTS.md 4 describes, in one run on
that image: `space`, `counter`, `uncommitted`, `kv`, `kvt`, `board`,
`race` with `writer`, `snapshot=`, the language's roots, `revision`,
`revflood`, `notes` and `pages` with the recipes of `tools/corrupt.sh`,
and with `incognito=1` `header`, `share`, `kvbench`, `kvtbench`,
`kvsync`, `pressure`, `evict`, `dirty`, `hoard` with `tidy`, `bench`,
`stall`, `boundary`, `objbench`, `rootlimit` and `rootgrow`. Each ended
as on 16 GiB. Then a sparse image of 100 GiB and four boots of
`tests/counter`.

| | |
|---|---|
| 64 GiB: pages, and what is free on a new store | 16,777,216; 16,775,125 |
| the store opened, 2 to 57 objects, 55 boots | 8.8 to 16.5 ms, the median 10.1 |
| commit lines that name a node, 3,382 of them: with a copy past the last page of 16 GiB | 1,455; the highest page 16,776,157 |
| `tests/objbench` on it, `incognito=1` | 16,320 objects in 5.81 s, of which the commits 1.25 |
| 100 GiB: what `sv` takes | "its first 68719476736 bytes are the store" |
| the store opened on it, 2 objects, three boots | 10.7 to 12.5 ms |
| the image past its first 64 GiB after the four boots | no data: a hole to its end |

What to take from it:

- The store's tests run on 64 GiB as on 16. A node's second copy goes
  to the far half of the device, so two commit lines in five name a
  page that a device of 16 GiB does not have, and the corruption
  recipes found a superblock's second copy at page 16,777,214.
- An open at 64 GiB reads and hashes a bitmap of 2 MiB where 16 GiB
  has 512 KiB, and this sitting does not show what that costs: the
  medians are 10.1 ms at 64 GiB and 9.7 at 16, inside the spread of
  either. It is not the 3 ms that the other entry's 6.5 to 6.9 would
  suggest.
- Of a larger device `sv` takes the first 64 GiB and writes nothing
  after them. The superblocks' second copies are then the last two
  pages of the 64 GiB: `corrupt.sh super newer both` broke pages 1 and
  16,777,215, and the next boot took the other superblock, a
  generation back.

Not measured: a store filled past 16 GiB, the images being sparse and
the tests small; the allocation's scan of 32,768 extents on a full
device; a real drive; the Pi.
