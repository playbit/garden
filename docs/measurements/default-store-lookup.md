# 2026-12-31, record lookups in a program's default store, µs

**With 1,024 records a lookup that finds nothing takes 5 µs, where it took
4 ms.** The first 8 bytes of a record take about 0.1 ms, from 4.1 ms, and a
save about 0.95 ms, from 4.5 ms.

[Mounted archives](record-lookup.md) have been looked up through their
writer's mapping since December 26. A program that keeps its records in its
default store still took a new snapshot of the index for each lookup, and
Bedrock loaded and hashed 2 MiB again for each block on the path. A project
in Home is such a program. It now uses its own mapping from the first record
that it finds or saves.

| Records | No such key, before | after | First 8 bytes, before | after | Save, before | after |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 64 | 400–406 | 4–6 | 491–515 | 129–200 | 524–557 | 248–306 |
| 128 | 909–937 | 4–7 | 1,005–1,073 | 93–104 | 1,098–1,117 | 357–425 |
| 256 | 2,029–2,073 | 5 | 2,078–2,134 | 86–104 | 2,109–2,137 | 501–624 |
| 512 | 3,912–4,045 | 5 | 3,986–4,131 | 93–115 | 4,082–4,290 | 842–1,034 |
| 1,024 | 3,920–4,078 | 4–6 | 4,073–4,195 | 91–110 | 4,431–4,562 | 878–1,012 |
| 1,024, program started again | 3,818–4,132 | 17–22 | 3,735–4,420 | 85–299 | | |

The mean of 64 lookups a sample, records of 300 bytes. Three rounds, the two
builds turn about, each on a fresh 256 MiB unencrypted disk. Each round has
two or more starts with all records in place.

A program that starts again takes a snapshot for each lookup until one finds
a record. The last row is timed after that. Until then a lookup takes what it
did before, so a program that first asks for many keys that are not there
gains nothing for those.

A mounted archive took 5–10 µs for no such key and 98–286 µs for the first
bytes in one round each way, with no difference between the builds.

`tests/hello` and Bedrock are the same bytes in both builds. Hello took
1,093, 1,097 and 1,103 ns a sync round trip and 5 ns a batched op.

[Garden VM setup](README.md#november-2026-mac-setups) with EL0 cells, built
from `2414b60b8` without and with the change to `cell/record.c`. Other
sessions were at work, with a one-minute load of 8 to 10 on 18 cores.
