# 2026-12-18, collecting reused launch slots

Apple M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3 with
4 KiB pages, four vCPUs, 2 GiB RAM, EL0 without nesting. Both local
variants started at `17939f351` with the same gateway forwarding
and display handoff. A Mac build was running throughout.

## One slot, two launches

A test first cell used the starter in [init](../../apps/init.c).
It launched an immediately returning program in slot 0 and left its
ENDED on the CQ. A second launch in 0 returned 9. The first returned 7.
The fixture presented the second notice first and withheld both global
reports. It also refused a stale stop and collected a third, unwired
launch after requesting an exact stop.

- **A.** Keep the two Cell handles. Dispatch ENDED with the complete
  code and startup phase. Collect 9, then 7.
- **B.** At reuse take 7 from the old handle before registering the
  successor. Take 9 at its notice. Ignore the stale notification. In this
  experiment alone, setting argument b of CELL_TAKE to 1 returned
  `2 * (code - SYS_EXIT_FAULTED) + ready`. The zero form used by G
  stayed unchanged. This tested taking the full result at both sites.

Each VM ran 64 pairs. The guest summed counter ticks around registration,
wiring and result dispatch, including drops and any takes. Divide by
the 24 MHz counter rate and 128 launches. Spawn, waiting, stale stop,
unwired check and legacy forwarding are outside the interval. Nine
pairs of VMs alternated which variant ran first. The wide spread under
contention rules out a precise speed comparison.

| Per launch | A | B |
|---|---:|---:|
| Median | 5.614 µs | 19.775 µs |
| Range | 3.764–115.773 µs | 9.893–58.446 µs |
| Extra take operations per pair | 0 | 2 |
| Peak occupied records | 2 | 1 |
| Reserved launch table | 19,456 B | 19,456 B |
| Prototype init image | 176,912 B | 176,368 B |
| Prototype Bedrock | 422,160 B | 422,184 B |

The old image reserved 19,968 bytes for 64 slots and 2,688 for eight
pending starts. Both variants save 3,200 bytes in these tables.
The separate 17,920-byte desktop replay array is unchanged.
Sizes come from the guest's `sizeof`, `llvm-nm -S` and the flat binaries.
The table describes the comparison builds before cleanup.

A retains the phase without changing the syscall. B saves one occupied
record here but still needs the same admission bound. A variant taking
only on collision would save one call per pair while retaining two
result paths. With A, 64 uncollected launches occupy all 64 records.
Further starts are refused until one is collected.

## Production footprint

On the same build, the final record stores the service role in the
launch alongside the binary. It survives replay and cannot follow the
slot into another launch. Removing the separate ordinary-start flag
lets the record fit in 296 bytes. The 64 records use 18,944 bytes,
3,712 bytes less than the original two tables. The desktop replay
array still uses 17,920 bytes. The flat init image went from 176,528
to 176,056 bytes. Bedrock went from 422,152 to 422,168 bytes with
the legacy forwarding change. The timing samples above belong to
the comparison builds.

## Regression

After `gmake`, run `python3 tests/start/check.py`. The permanent
[fixture](../../tests/start/init.c) strengthens the ordering check by
returning 7 before READY and 9 after it. The first notice survives
the private compiler preface. Both complete before init reads either
global report. With a display stop requested, the fixture checks both
a clean exit and an actual stop. The [desktop test](../../tests/desktop-start.py)
stops one paused client between display attempts and checks that a
client lost with the scene reopens on its previous state. These tests
run the production path. The experimental take encoding is local to
the comparison.
