# 2026-12-31, one program read from a pinned project, time, trips and memory

[Usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.2 (Darwin 27.2.0), 16 KiB host pages, Linux 7.3.3 with
4 KiB pages, four vCPUs, 4,096 MiB, EL0 without nesting. Other builds ran
on the Mac, with a one-minute load average of 12 to 26 at the
end of each tree. It was highest for the full tree, whose times spread the
most. The counts were the same in
every sample. Times are medians with their range.

**This measures a prototype.** Its code is not on main. It is commit
`eefafc1e6` of the branch `claude/pinned-project-reads-prototype`, with
the on-demand preparer of [the same experiment](https://github.com/playbit/garden/pull/1073)
at `e905cfca7`. Its resolver is superseded by `3981338c2` of
`claude/garden-pr-1073-experiment-a-61f272`, which fixes a type bound on a
guess that stayed after a retry and could build a program that C refuses.
Reads and trips are [the same with it](pinned-namespace-reads-guesses.md),
and the times were not taken again on a quiet machine. After `gmake`, `gmake native-seed` and
`gmake _build/storeverify` there:

```sh
python3 -B tests/pinned-reads.py
python3 -B tests/pinned-scale.py --tree small --out DIR
```

The other trees are `garden`, `art`, `large` and `full`. Each has a disk of
its own and two boots after the import.
[The test](https://github.com/playbit/garden/blob/eefafc1e69e55511a654fc332cee01efc22236a7/tests/pinned-scale.py) imports a project through the
filesystem program that holds one in Home and keeps a branch at one
revision. It opens that revision, lists the project's top folder to see
that `src` is not contested, narrows the session to `src` and
prepares `tests.hello.main`, asking for a listing or a file at a time.
The control is the capture that Home's Run makes today,
`sys.review.project.inputs`, and then the same preparer on its frames.

| Tree | Files | G files | G source | Tokens, millions |
|---|---:|---:|---:|---:|
| Small | 10 | 3 | 442 B | |
| Garden | 3,807 | 723 | 7.4 MiB | 1.7 |
| Artwork | 6,807 | 723 | 7.4 MiB | 1.7 |
| Large | 7,807 | 4,723 | 21.3 MiB | 7.5 |
| Full | 15,507 | 12,423 | 30.5 MiB | 11.2 |

Artwork is Garden and 3,000 small text files in 30 folders under
`src/photos`. Large and full are Garden and generated G files. Both are over the
20 MiB of a capture, the 3.1 million tokens of a unit and the C compiler's
1,024 namespaces. Full nearly reaches the 16,384 files and folders that
the filesystem can show.

## Preparation

Warm, seven samples a tree, in ms. Small prepares `tests.greeting.main`.

| Tree | Pin | Prepare | Trips | Files read | Bytes read |
|---|---:|---:|---:|---:|---:|
| Small | 0.7 (0.6–1.3) | 4.2 (3.4–5.2) | 56 | 2 | 350 |
| Garden | 12.6 (11.7–13.5) | 21.5 (19.0–24.4) | 756 | 2 | 14,051 |
| Artwork | 18.1 (17.6–21.5) | 122 (114–133) | 6,971 | 2 | 14,051 |
| Large | 22.6 (20.7–30.6) | 18.6 (15.7–42.1) | 847 | 2 | 14,051 |
| Full | 54.7 (47.1–61.4) | 26.6 (18.5–34.0) | 967 | 2 | 14,051 |

- The pin has the revision, the list of the top folder and the narrower
  session. Its trips are not counted. It grows with the project, since the
  filesystem projects every row of a revision to show one. It reads no file.
- The first preparation after a boot, pin included, took 41.6 ms on
  Garden, 135 on artwork, 57.5 on large and 95.2 on full, one sample each.
- After a save of `tests/hello.g`, two samples a tree read 13 bytes more
  with the same trips.
- `tests.clicker.main` read 5 files, 40,066 bytes. After the pin it took
  32.1 ms on Garden in 961 trips, 133 on artwork in 7,176 and 30.2 on large
  in 1,052. On full it took 70.0 (29.0–337) in 1,172.

## Whole capture

Four samples a tree.

| Tree | Capture, ms | Entries visited | Result |
|---|---:|---:|---|
| Small | 5.2 (3.6–7.2) | 7 | 600 B |
| Garden | 541 (507–622) | 810 | 8,195,168 B |
| Artwork | 1,676 (1,503–1,879) | 3,841 | 8,195,168 B |
| Large | 2,635 (2,499–2,928) | 4,851 | `Full` |
| Full | 10,700 (5,948–16,750) | 12,611 | `Full` |

The preparer then took 59.7 ms (56.7–62.0) for Hello on Garden's frames.
On small, Garden and artwork both ways gave the same record root for each program,
and the capture had the bytes that the host expects. Large and full have
no capture to compare with. The control shares the preparer, so this
compares the reads and not the resolver.

## Where the trips go

Hello needs two folders listed, `src` and `src/tests`, with 325 entries
on Garden. Each entry takes a `NEXT` and a `CLOSE`, 650 trips. The
listing also looks below each folder in it for a G file on a path that a
name can spell. That was about 80 trips on Garden. It visits the whole
width of a folder before it goes deeper, so 40 generated folders side by
side added 91 trips, and 100 added 211.

The look is needed for the meaning. With `games/pong/physics/readme.txt`,
or `shop/art/cart.wgsl` beside `shop.g`, a folder without G would otherwise
take a name from an outer file or refuse a valid program.

**A folder without G is visited to its end, on every preparation.** The
3,000 files of the artwork tree added 6,215 trips and 101 ms to Hello,
which uses none of them. A failure in such a folder stops the program too.

A stand-in for the preparer asked for the same bytes in both ways, eight
samples each on Garden:

| Program | Way | Trips | Time, ms |
|---|---|---:|---:|
| Hello | List each folder | 753 | 20.8 (17.2–25.9) |
| Hello | Look up each name | 19 | 1.8 (1.4–2.4) |
| Clicker | List each folder | 1,112 | 34.6 (33.1–38.6) |
| Clicker | Look up each name | 645 | 40.1 (33.6–50.9) |

Hello's lookups took 1.4 ms (1.3–2.0) on artwork, where listing took 128.
Of Clicker's 500 lookups 477 found nothing. A lookup also misses a name
that two branches made. The stand-in reads 22 files for Clicker, every
namespace that a name could mean. The preparer reads 5.

## Memory

The most that the fixture's cells and the filesystem held together, in
MiB, in the first boot after the import. The gateway was polled about 40
times in each phase, so a short peak can be missed, as it was for the preparer on
large in the second boot. Preparing from a capture is left out for that
reason.

| Tree | Idle | Preparing from the folder | Capturing |
|---|---:|---:|---:|
| Garden | 48.2 | 100.9 | 71.6 |
| Artwork | 52.6 | 105.3 | 76.2 |
| Large | 54.7 | 107.4 | 84.9 |
| Full | 76.3 | 124.6 | 106.6 |

Preparing from the folder added 48 to 53 MiB. Most of it is a cell and
the preparer's tables, which have the size of the limits.

## Import, and a second view

The import of Garden, artwork, large and full took 4.7, 7.9, 11.1 and
22.7 s in 21, 21, 66 and 126 saves, one sample each. It is paid once.

With Main open, a pin answered on all but the full tree, where it gave `Full`.
All open views share one table of 16,384 entries. Two different views of a
project fit up to about 8,000 entries.

Finding a file by its Blob ID alone took a visit to every entry: 60.9 ms
(53.7–63.5) on Garden, 857 ms (497–1,274) on full.
