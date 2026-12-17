# 2026-12-16, local file CLOSE, time to durable receipt

A [local close](../../src/sys/fs.g#L385-L462) commits the immutable blob
before the namespace group. Waiting for the group's store generation
covers both. The comparison changes only the SYNC argument to the first
seal. Both builds use the same [two barriers per ordinary flush](../../lib/ostore.c#L3680-L3712).

## Named Sketch drawings

Relative to main at `1bacff34`, median time fell by 7.25 ms (44%) on
small drawings and 8.62 ms (41%) on nearly full drawings. Both sizes
improved in every pair. Nearly full saves still reached 19.51 ms.

| Body bytes per lift | Build | Median ms | p95 ms | Four boot medians in order, ms |
|---|---|---:|---:|---|
| 194–1,314 | Main | 16.42 | 21.02 | 17.30, 16.31, 15.35, 19.06 |
| 194–1,314 | One wait | 9.17 | 11.59 | 9.09, 9.10, 9.15, 9.46 |
| 652,994–654,114 | Main | 21.16 | 23.40 | 20.80, 20.23, 21.21, 21.97 |
| 652,994–654,114 | One wait | 12.54 | 19.18 | 13.04, 12.25, 12.63, 12.25 |

[Named drawing fixture](../running.md#named-sketch-drawings) on the
[usual M5 Max Garden VM](README.md#the-usual-machine), macOS 27.2,
16 KiB host pages, Linux 7.3.3 with 4 KiB pages, EL0 without nesting,
four vCPUs, 4,096 MiB, headless, full disk synchronization. Standard
`gmake` build. Copy `_build/tests/sketch_files.g.bin` from each build.
Alternate them in `tests/sketch-files.py` by changing only the path to
that binary, keeping it fixed across each save, power cut and recovery.
The binary spawns its own filesystem cell. Use the same PR image, local
font fixture and pinned opener for both, with a fresh 2 GiB sparse disk
per trial.

Four pairs, main first in pairs 1 and 3. Wait for two consecutive one-second
`iostat` samples with at least 75% CPU idle before each save boot. Idle
was 75–96% before and 69–91% during the save VMs, excluding the first
cumulative sample. All eight trials completed. No lifts were trimmed.
Two preliminary pairs overlapped builds or other suites (65–80% idle
during save) and are separate from the four pairs above.

The [fixture](../../src/tests/sketch_files.g#L210-L235) saves every 16
segments up to 128. It then fills the same drawing to 65,280 without
lifting and adds another 16. The first large save publishes 65,168 new
segments since the last small save. Each of the next seven adds 16,
ending at 65,408. Eight lifts per size per boot give 32 samples per row.

The counter spans sending Lift through the owner's report, including
encoding, Channel traffic, conditional publication and SYNC. Generating
input, filling the drawing and checking length and revision are outside
the timer. P95 is nearest rank. Four boots limit tail
estimates. The [session prefix](sketch-sessions.md) and the ten bytes
per segment are unchanged.

## Where the time went

Two additional pairs in opposite order used disposable probes around
the same 16 lifts per boot (80–85% idle during save). The service waited
twice per lift on main and once with this change. The first large lift
took five commits and the other seven took four in both builds,
including spill checkpoints. All values are medians over 16 lifts per row except
mean CPU. These timings include instrumentation.

| Size | Build | Commits | Publish ms | Wait ms | fsync calls | Written KiB | CPU ms | Peak charge increase B |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| Small | Main | 2 | 0.22 | 16.53 | 4 | 240 | 1.65 | 136,550 |
| Small | One wait | 2 | 0.26 | 7.73 | 2 | 168 | 1.66 | 136,550 |
| Large | Main | 4 | 1.02 | 17.18 | 4 | 1022 | 3.60 | 726,815 |
| Large | One wait | 4 | 0.94 | 8.87 | 2 | 950 | 3.97 | 726,815 |

Publish sums [commit processing](../../bedrock/space.c#L2610-L2622)
before each [flush wait](../../bedrock/cell.c#L1252-L1268). Wait sums
time inside those waits. Written counts successful guest store pwrite
bytes. One small lift with one wait saw three fsync calls. A background
flush can overlap the timed interval. Actual SSD writes are unobserved.
CPU combines Bedrock process usage and live cell CPU
(10 ms cell accounting ticks, so treat small differences cautiously).
Peak is the increase in the caller's shared charge sampled at syscall
dispatch. It excludes the block pool and host caches.

Both builds sent nine Channel messages (3,708 bytes) per lift and copied
the full body through Memory in one call for small drawings and ten for
large ones. That count covers only the syscall leg. Staging and
serialization are unchanged.

## Repeated saves

The probes also timed eight identical rewrites followed by eight toggles
of the final ink byte per size and boot. Use a new named drawing, seed
it with 128 or 65,408 segments, reset only the saved count and call
[save](../../src/sketch/file.g#L114-L149) with the prior revision.
Each call uses a fresh request ID and must advance the revision.
These medians cover encoding through CLOSE without the Lift round trip.
History grows between cases. Compare builds within a row.

| Body bytes | Edit | Main ms | One wait ms |
|---:|---|---:|---:|
| 1,314 | Identical | 19.82 | 10.82 |
| 1,314 | One byte | 20.90 | 11.08 |
| 654,114 | Identical | 23.82 | 14.41 |
| 654,114 | One byte | 23.54 | 14.75 |

Across these rewrites and the lifts above, all 96 saves per build had
the expected wait count. A real lift with no new input submitted no
body and made no commit.
The diagnostic mount used 20 File IDs for the extra drawings. An initial
diagnostic run exhausted the ten-ID fixture and is excluded throughout.
