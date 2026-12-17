# 2026-12-16, Sketch session prefix, bytes and save latency

I ran [the named drawing test](../running.md#named-sketch-drawings)
twice on 19afe615 with this change and the standard build. Each run
used the [usual Garden VM](README.md#the-usual-machine) on the M5 Max
with EL0 cells, 4,096 MiB and a fresh 2 GiB sparse disk. The two runs
were sequential on a busy host. The one-minute load average was between
36 and 49 at spot checks during the runs.

| Committed segments | Body bytes per save | Run 1 median ms (range) | Run 2 median ms (range) |
|---:|---:|---:|---:|
| 16–128 | 194–1,314 | 21.25 (20.31–28.33) | 25.57 (18.80–31.72) |
| 65,296–65,408 | 652,994–654,114 | 25.30 (23.85–28.38) | 42.37 (37.80–57.54) |

Each row covers eight consecutive lifts per run, 16 segments apart.
Before the second series the caller fills the live sheet to 65,280
segments without lifting. The guest counter runs from sending Lift
through receiving the owner's report after synchronous close. It includes
serialization, channel traffic and the durability wait. Both series
completed in both runs. The spread between runs makes a precise estimate
of the extra cost of a nearly full page difficult.

Sketch submits one complete body at each lift. The test checks the
acknowledged byte count against the published descriptor length and
the revision returned to the owner. The 33-byte session prefix and the
private drawing version cost 34 bytes, plus ten per segment. A full
sheet takes 655,394 bytes. These are logical writes to the file service.
Filesystem metadata, receipts and physical block writes are outside
the count. The larger series crosses
the service's [512 KiB staging limit](../file_system.md#local-seal-and-read).
