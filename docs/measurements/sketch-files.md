# 2026-12-16, named Sketch drawings, bytes and save latency

I ran [the named drawing test](../running.md#named-sketch-drawings)
twice on 8274ee07 with this change and the standard build. Each run
used the [usual Garden VM](README.md#the-usual-machine) on the M5 Max
with EL0 cells, 4,096 MiB and a fresh 2 GiB sparse disk. Other Garden
regression tests ran alongside the first run. I ran the repeat separately.

| Committed segments | Body bytes per save | Run 1 median ms (range) | Run 2 median ms (range) |
|---:|---:|---:|---:|
| 16–128 | 193–1,313 | 18.38 (17.90–26.11) | 61.72 (52.66–142.36) |
| 65,296–65,408 | 652,993–654,113 | 22.68 (21.94–27.30) | 48.55 (37.59–63.69) |

Each row covers eight consecutive lifts per run, 16 segments apart.
Before the second series the caller fills the live sheet to 65,280
segments without lifting. The guest counter runs from sending Lift
through receiving the owner's report after synchronous close. It includes
serialization, channel traffic and the durability wait. Both series
completed in both runs. The variation between boots exceeds the difference
between sizes, so these runs give no reliable ordering by latency.

Sketch submits one complete body at each lift. The test checks the
acknowledged byte count against the published descriptor length and
the revision returned to the owner. Each body costs 33 bytes plus ten
per segment, reaching 655,393 bytes on the final segment. These are
logical writes to the file service. Filesystem metadata, receipts and
physical block writes are outside the count. The larger series crosses
the service's [512 KiB staging limit](../file_system.md#local-seal-and-read).
