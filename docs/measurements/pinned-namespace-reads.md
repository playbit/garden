# 2026-12-31, one program read from a pinned project, time, trips and memory

[Usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.2 (Darwin 27.2.0), 16 KiB host pages, Linux 7.3.3 with
4 KiB pages, four vCPUs, 4,096 MiB, EL0 without nesting. Other builds ran
on the Mac, with a load average of 60 to 110. **Compare the counts first.**
They were the same in every sample. The times have wide tails, so each is
a median with its range.

[The test](../../tests/pinned-scale.py) imports a project through the
filesystem program that holds one in Home. It keeps a branch at one
revision and prepares `tests.hello.main` from that revision's `src`
folder, [a listing or a file at a time](../source-build.md#reading-a-pinned-folder).
The control is the capture that Home's Run makes today,
`sys.review.project.inputs`, followed by the same preparer on its frames.
Each tree has one disk and two boots after the import. The commit is
`3155f2955`, with the on-demand preparer of `fa1de21b0`. Two later changes
were counted again on Garden: a merge of main, which added one file to
`src/tests` and so two trips, and listing a file's own folder before its
definitions are declared. Listings, files and bytes stayed the same.

| Tree | Files | G files | G source | Tokens |
|---|---:|---:|---:|---:|
| Small | 10 | 3 | 442 B | |
| Garden | 3,794 | 721 | 7.4 MiB | 1,730,960 |
| Large | 7,794 | 4,721 | 21.3 MiB | 7,483,600 |
| Full | 15,494 | 12,421 | 30.5 MiB | 11,243,180 |

Large and full are Garden and generated G files. Both are over the
20 MiB of a capture, the 3,145,728 tokens of a unit and the C compiler's
1,024 namespaces. Full has 15,886 of the 16,384 entries that the
filesystem can show.

## Preparation

Warm, seven samples a tree, in ms. The pin opens the revision and narrows
it to `src`. Small prepares `tests.greeting.main`.

| Tree | Pin | Prepare | Trips | Files read | Bytes read |
|---|---:|---:|---:|---:|---:|
| Small | 0.4 (0.4–0.6) | 5.5 (3.6–10.9) | 48 | 2 | 350 |
| Garden | 16.9 (14.9–27.3) | 39.5 (27.6–201.9) | 671 | 2 | 14,051 |
| Large | 36.5 (29.3–56.0) | 29.1 (23.6–294.8) | 673 | 2 | 14,051 |
| Full | 73.0 (68.3–97.1) | 20.9 (18.6–111.5) | 673 | 2 | 14,051 |

The pin grows with the entries of the project, since the filesystem
projects every row of a revision to show one. It reads no file. The
preparation does not grow. The first after a boot took 30.6, 44.1 and
23.7 ms on the three big trees, one sample each. After a save of
`tests/hello.g` two samples a tree read 13 bytes more with the same trips.
`tests.clicker.main` reads 5 files, 40,066 bytes, in 819 to 821 trips.

## Whole capture

| Tree | Capture, warm | Range | Entries visited | Result |
|---|---:|---:|---:|---|
| Small | 6.2 ms | 5.1–9.5 | 7 | 600 B |
| Garden | 2,547 ms | 902–5,693 | 808 | 8,180,312 B |
| Large | 6,244 ms | 3,541–11,467 | 4,849 | `Full` |
| Full | 10,037 ms | 8,817–13,379 | 12,609 | `Full` |

Four samples a tree. Garden's fastest capture in any phase took 788 ms,
and no pin and preparation of Hello took more than 230 ms. The preparer
then needed 72.3 ms (63.5–129.0) on Garden's frames. On small and Garden both ways gave the
same record root for each program, and the capture had the bytes that the
host expects, which a later run on the merged tree checked. On large and full there is no capture to prepare from.

## Where the trips go

The two folders that Hello needs have 324 entries on Garden, nearly all
in `src/tests`. Each takes a `NEXT` and a `CLOSE`, 648 of the 671 trips. A stand-in for the
preparer asked for the same bytes both ways, eight samples each:

| Program, on Garden | Way | Trips | Time, ms |
|---|---|---:|---:|
| Hello | List each folder | 668 | 37.7 (20.5–60.0) |
| Hello | Look up each name | 19 | 4.3 (2.0–8.8) |
| Clicker | List each folder | 958 | 65.5 (39.3–129.9) |
| Clicker | Look up each name | 645 | 103.3 (60.9–174.0) |

Of Clicker's 500 lookups 477 found nothing. Lookup also misses a name that
two branches made. It reads 22 files here, since the stand-in reads every
namespace that a name could mean and the preparer reads 5.

## Memory

The most that the fixture's cells and the filesystem held together, in
MiB. The gateway was polled about 40 times in each phase, so a short peak
can be missed. This is the first boot after the import. The second was
within 2.1 MiB, except that on Garden it saw 69.9 MiB for the last column
and so missed that peak.

| Tree | Idle | Preparing from the folder | Capturing | Preparing from a capture |
|---|---:|---:|---:|---:|
| Garden | 48.1 | 100.9 | 71.9 | 117.9 |
| Large | 56.8 | 109.6 | 87.1 | refused |
| Full | 78.4 | 131.2 | 108.6 | refused |

Preparing from the folder adds 53 MiB on each. Most of it is a cell and
the preparer's own tables.

## Import, and a second view

The import took 5.8, 42.8 and 30.7 s in 21, 66 and 126 saves, one sample
a tree. It is paid once.

With Main open, a pin answered on Garden and large, and `Full` on full.
All open views share one table of 16,384 entries. Two different views of a
project fit up to about 8,000 entries.

Finding a file by its Blob ID alone took a visit to every entry: 158.6 ms
(113.8–313.2) on Garden, 1,492 ms (776–2,226) on full.
