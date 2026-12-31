# 2026-12-31, Garden's own tree as a project, import, export and memory

**Garden's tree is a project six seconds after the command starts.** It is
3,715 files with 34.8 MB. A branch of it is written back to a directory in
2.8–3.9 s, byte for byte. Home and its cells hold at most 237 MiB while
either runs, against 167 MiB before the import.

Three runs, each on a clone of one freshly installed Desktop disk:

| | Three runs |
| --- | --- |
| `garden project import` | 6.1, 6.1, 6.4 s |
| `garden thread export` of a branch | 2.9, 2.8, 3.9 s |
| Save `docs/running.md`, 292 KB, as an agent | 52–64 ms |
| The branch's page after a power off, once Home is up | 0.9–1.1 s |
| What the disk image takes, before and after | 48 MB, 229–264 MB |

The image grows with what was ever written. The store had not collected.

## Memory

The most that each program held, from `garden cells` about seven times a
second. A shorter peak would not show. Home's share includes the project's
filesystem and its conversations, up to 958 MiB in all.

| | Idle | Import | Export |
| --- | --- | --- | --- |
| Home with the project's cells | 167 MiB | 237 MiB | 218 MiB |
| Source | 270 MiB | 270 MiB | 270 MiB |

No other program changed. The import holds one top entry of the directory at
a time, at most 16 MiB.

## What a build takes from the tree

A run of `tests.ui_edit.main` gathers the G files and the assets that they
name, 7.9 MB of the 34.8, in 0.4–0.6 s. The function had the same code hash
as the Mac's own compiler gives. Docs, tests and tools outside `src` are
not read.

## Setup

[M5 Max host](README.md#november-2026-mac-setups) and Garden VM with EL0
cells and Home's default window size, offscreen. Other sessions were at work,
with a one-minute load of 6 to 11 on 18 cores. `tests/home-tree.py` repeats
the import, the exports and the saves and prints their times.

After the exact reads were bound to their branch, three more runs with a load
that fell from 14 to 8 took 8.3, 7.1 and 6.3 s to import, and 5.7, 3.2 and
3.3 s to export. Memory was the same. The times
above need a Mac with little else to do.
