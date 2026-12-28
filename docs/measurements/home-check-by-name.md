# 2026-12-27, Home's desktop without the compiler's source, MiB and s

**Everybody who changes their desktop checks about 800 fewer definitions.** A
desktop now stages with 1,184 MiB in place of 1,248, and in 8.5 s in place
of 10.1.

Home hands the text editor [a program of the compiler's](constant-controls.md#in-home)
that finds the constants in a G file. It named that program with `sourceof`,
which made the compiler's source a part of Home's. Now it asks Source for the
program by its name on main.

*Before* is `bb849d542`, *after* that with this change. Both ran on an M4 Pro
Mac mini that others were using too, in Garden VMs with four vCPUs.

| | Before | After |
|---|---:|---:|
| Definitions of `sys.compiler` in the source of Home | at least 797 | 7 |
| Least `mem=` to stage Home's drawings as the desktop, steps of 16 MiB | 1,248 | 1,184 |
| Least `mem=` to stage `sys.garden.main` | 1,248 | 1,184 |
| Staging the drawings with 2,048 MiB, median of 3 (range), s | 10.1 (10.0–10.8) | 8.5 (8.5–9.4) |

## Opening a G file

From the press on **Open** to the controls, on a new disk of the packaged
Garden.app in 2,048 MiB. Three disks of each, taking turns.

| | Before | After |
|---|---:|---:|
| The first G file, which builds the check, median (range), s | 6.7 (6.7–6.9) | 7.0 (6.3–7.7) |
| Later ones, medians of 7, ms | 21–22 | 18–22 |

The lookup by name is not visible in either. The first opening took 0.92 s on
an idle M5 Max in [the earlier entry](constant-controls.md#in-home). Here
the build of the check shared 14 cores with a load of about 90 to 130.
