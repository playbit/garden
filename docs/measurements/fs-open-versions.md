# 2027-01-01, nine versions of a project as large as Garden open at once, memory and time

**All nine versions that a project can show are open at once, with 4,717 files
and folders each.** Before this change the third filled the table that they
share. Each takes about 7 MiB. An open takes as long as before, and a small project starts with 4 MiB less.

Garden's own tree at `5a29d5a7b` has 3,841 tracked files in 290 folders. The
project here has the shape of that tree and is a seventh larger. The
filesystem has ten sessions. One of them shows the catalogue of branches, so
nine can each show a version of their own.

| Memory that the filesystem's cell holds | Before | This change |
| --- | --- | --- |
| At the start | 25.1 MiB | 21.0 MiB |
| One version open | 39.3 MiB | 37.6 MiB |
| Three | 48.5 MiB | 48.9 MiB |
| Nine, before and after a save in each | refused | 85.4 and 94.4 MiB |

That is about 1.5 KB for a file or folder in each version, and comes to
some 100 MiB for 65,536 of them. When a version closes, the cell keeps that memory
for the next one that opens. The cell may hold 962 MiB in a Garden with 2 GiB.

The tables of files and of their contents were fixed before, at 17,410 entries,
and are now as large as what was open. So the start costs less.

| | Smallest | Median | Largest | Count |
| --- | --- | --- | --- | --- |
| Open, before, three versions | 18 ms | 28 ms | 74 ms | 24 |
| Open, this change, three | 15 ms | 23 ms | 37 ms | 24 |
| Open, this change, nine | 15 ms | 26 ms | 134 ms | 72 |
| The ninth of them | 28 ms | 34 ms | 99 ms | 8 |
| One save with three open, before | 47 ms | 50 ms | 63 ms | 8 |
| One save with three open, this change | 44 ms | 56 ms | 65 ms | 8 |
| One save with nine open, this change | 39 ms | 42 ms | 65 ms | 8 |

The ranges overlap, so the first two rows show no difference. A count of a save
is the mean over the open versions of one boot.

## The index from contents to files

A file joins the end of a chain with the files that have the same content, and
each open version adds an entry to it. With the 256 chains from before, the
ninth version spent 103–193 ms in this index. With 1,024 chains it took
20–36 ms and with 4,096 it took 8–10 ms. The change has 1,024, since a check
copies all of them onto its stack.

## A project at its own limit

One branch may have 16,384 files and folders, and four such versions fill the
table. A project of that size with about 1,020 saves mounts, opens and reads in
11.0–24.7 s before and 11.6–25.7 s after, with medians of 22.2 and 22.3 s
over six boots each.

## Method and limits

Apple M5 Max (Mac17,7), macOS 27.3, the November
[Garden VM setup](README.md#november-2026-mac-setups) with EL0 cells, 2 GiB and
four CPUs. Each boot had its own copy of an unencrypted 256 MiB disk. Both builds
have the same compiler and differ only in `sys.fs`, and ran in turns. In the last
comparison they ran side by side. Other work ran on the Mac, with a one-minute
load of 98 to 166 on 18 CPUs, so compare the times only within a table. Each
body was different for the times and shared by 28 files for the memory. The memory is from one boot of each build,
as `garden cells` shows it. The times of the index come from an earlier form
of this change with clock reads around it, in a few boots of nine opens each.

[fs_views](../../tests/fixtures/fs-store/fs_views.g) is the test
([recipe](../running.md#projects-with-branches)).

Not measured: the Raspberry Pi 5, an encrypted mount and more than nine
sessions.
