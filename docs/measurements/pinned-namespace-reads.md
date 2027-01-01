# 2026-12-31, one program read from a pinned project, time, trips and memory

[Usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.2 (Darwin 27.2.0), 16 KiB host pages, Linux 7.3.3 with
4 KiB pages, four vCPUs, 4,096 MiB, EL0 without nesting. Other builds ran
on the Mac, with a load average of 45 to 80. The counts were the same in
every sample. Times are medians with their range.

**This measures a prototype.** Its code is not on main. It is commit
`b7a365a9d` of the branch `claude/pinned-project-reads-prototype`, with
the on-demand preparer of [the same experiment](https://github.com/playbit/garden/pull/1073)
at `e905cfca7`. After `gmake`, `gmake native-seed` and
`gmake _build/storeverify` there:

```sh
python3 -B tests/pinned-reads.py
python3 -B tests/pinned-scale.py --tree small --out DIR
```

The other trees are `garden`, `large` and `full`. Each has a disk of
its own and two boots after the import.
[The test](https://github.com/playbit/garden/blob/b7a365a9d694c7cb5e3d8be249546435327b9a12/tests/pinned-scale.py) imports a project through the
filesystem program that holds one in Home and keeps a branch at one
revision. It opens that revision, narrows the session to `src` and
prepares `tests.hello.main`, asking for a listing or a file at a time.
The control is the capture that Home's Run makes today,
`sys.review.project.inputs`, and then the same preparer on its frames.

| Tree | Files | G files | G source | Tokens, millions |
|---|---:|---:|---:|---:|
| Small | 10 | 3 | 442 B | |
| Garden | 3,807 | 723 | 7.4 MiB | 1.7 |
| Large | 7,807 | 4,723 | 21.3 MiB | 7.5 |
| Full | 15,507 | 12,423 | 30.5 MiB | 11.2 |

Large and full are Garden and generated G files. Both are over the
20 MiB of a capture, the 3.1 million tokens of a unit and the C compiler's
1,024 namespaces. Full nearly reaches the 16,384 files and folders that
the filesystem can show.

## Preparation

Warm, seven samples a tree, in ms. Small prepares `tests.greeting.main`.

| Tree | Pin | Prepare | Trips | Files read | Bytes read |
|---|---:|---:|---:|---:|---:|
| Small | 0.2 (0.2–0.3) | 2.5 (2.1–4.1) | 56 | 2 | 350 |
| Garden | 11.8 (10.1–13.6) | 19.8 (17.0–22.9) | 756 | 2 | 14,051 |
| Large | 24.8 (22.5–29.1) | 22.9 (20.1–26.9) | 847 | 2 | 14,051 |
| Full | 52.0 (49.8–67.8) | 25.6 (23.8–36.5) | 967 | 2 | 14,051 |

- The pin grows with the project, since the filesystem projects every row
  of a revision to show one. It reads no file.
- The first preparation after a boot, pin included, took 37.7, 51.6 and
  128.4 ms on the three big trees, one sample each.
- After a save of `tests/hello.g`, two samples a tree read 13 bytes more
  with the same trips.
- `tests.clicker.main` read 5 files, 40,066 bytes, in 961, 1,052 and
  1,172 trips. It took 26.8, 29.3 and 28.5 ms after the pin.

## Whole capture

Four samples a tree.

| Tree | Capture, ms | Entries visited | Result |
|---|---:|---:|---|
| Small | 3.1 (2.6–3.3) | 7 | 600 B |
| Garden | 530 (501–552) | 810 | 8,195,168 B |
| Large | 3,429 (2,774–4,201) | 4,851 | `Full` |
| Full | 7,828 (6,327–9,578) | 12,611 | `Full` |

The preparer then took 54.1 ms (51.5–56.1) for Hello on Garden's frames.
On small and Garden both ways gave the same record root for each program,
and the capture had the bytes that the host expects. Large and full have
no capture to compare with.

## Where the trips go

Hello needs two folders listed, `src` and `src/tests`, with 325 entries
on Garden. Each entry takes a `NEXT` and a `CLOSE`, 650 trips. The
listing also looks beneath each folder in it for a first G file, since a
folder without one is no namespace. That was about 80 trips on Garden. It
visits the whole width of a folder before it goes deeper, so 40 generated
folders side by side added 91 trips, and 100 added 211.

A stand-in for the preparer asked for the same bytes in both ways, eight
samples each on Garden:

| Program | Way | Trips | Time, ms |
|---|---|---:|---:|
| Hello | List each folder | 753 | 17.4 (15.1–20.5) |
| Hello | Look up each name | 19 | 1.6 (1.5–2.2) |
| Clicker | List each folder | 1,112 | 30.6 (27.3–34.5) |
| Clicker | Look up each name | 645 | 38.5 (34.1–45.6) |

Of Clicker's 500 lookups 477 found nothing. A lookup also misses a name
that two branches made. The stand-in reads 22 files for Clicker, every
namespace that a name could mean. The preparer reads 5.

## Memory

The most that the fixture's cells and the filesystem held together, in
MiB, in the first boot after the import. The gateway was polled about 40
times in each phase, so a short peak can be missed. Preparing from a
capture was missed that way on Garden and is left out.

| Tree | Idle | Preparing from the folder | Capturing |
|---|---:|---:|---:|
| Garden | 48.2 | 101.2 | 65.1 |
| Large | 54.7 | 107.4 | 84.9 |
| Full | 76.3 | 129.1 | 106.6 |

Preparing from the folder added 53 MiB on each. Most of it is a cell and
the preparer's tables, which have the size of the limits.

## Import, and a second view

The import took 4.6, 10.2 and 26.1 s in 21, 66 and 126 saves, one sample
a tree. It is paid once.

With Main open, a pin answered on Garden and large, and `Full` on full.
All open views share one table of 16,384 entries. Two different views of a
project fit up to about 8,000 entries.

Finding a file by its Blob ID alone took a visit to every entry: 52.7 ms
(47.7–57.2) on Garden, 907 ms (601–1,854) on full.
