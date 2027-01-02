# 2027-01-01, Home's rows of project files, growing and linked, time and memory

**A folder of 1,000 files becomes rows in 0.2 ms, 18 ms before.** Home found
each file by going through every row and now follows a chain of a few. With
64,000 rows open at once, near the limit of 65,536, describing the window
takes 3.3 ms. Before, Home had room for 4,096.

M5 Max (Mac17,7), macOS 27.3, otherwise
[the usual machine](README.md#the-usual-machine) with EL0 cells. Other builds
and instances ran, with a load average of 15 to 25. Five boots of each
program, the two builds turn and turn about. *Before* is the fixed table of
4,096 rows and 1,024 entries a folder.

A test program fills Home's rows without a file system, opens every folder in
the list on the left and shows the last one's page, in a window of 771 × 800.
It calls `views.listed` for a folder and `ui.describe` of the file browser 401
times. *Describing* is what Home does for a frame when something changes. It
leaves out the compositor and the GPU. The medians of the five boots, with
their range:

| Folders × files | Last folder listed | | Describing, median | | Describing, 99th percentile | |
| --- | --- | --- | --- | --- | --- | --- |
| | before | now | before | now | before | now |
| 1 × 128 | 74 (57–82) µs | 26 (22–29) µs | 80 (73–80) µs | 75 (71–82) µs | 151 µs | 151 µs |
| 1 × 686 | 1.2 (1.0–1.4) ms | 0.13 (0.12–0.14) ms | 96 (90–97) µs | 91 (86–97) µs | 178 µs | 168 µs |
| 3 × 1,000 | 18 (17–19) ms | 0.20 (0.18–0.26) ms | 200 (196–212) µs | 141 (137–146) µs | 320 µs | 334 µs |
| 1 × 16,384 | | 3.8 (3.5–4.9) ms | | 0.75 (0.60–0.86) ms | | 1.7 ms |
| 4 × 16,000 | | 12 (11–13) ms | | 3.3 (2.4–3.6) ms | | 6.3 ms |

Listing goes through all rows once to link them, so near the limit each folder
that is read costs a frame or two. The scene scrolls a list without Home, which
describes again only when rows come near that it has not described.

## Garden's own tree

An installed desktop with this tree as a project, 3,842 files, and another of
5,023, offscreen, three boots each. From the press on `docs/measurements` with
its 686 entries until `garden tree` has the first of them, its own time
included:

| | Before | Now |
| --- | --- | --- |
| The folder shows | 0.12–0.16 s | 0.13–0.15 s |
| Home's share, idle | 270.2 MiB | 268.3 MiB |
| Home's share, with that folder open | 274.9 MiB | 273.0 MiB |

Home no longer reserves the table, a list for the outline, one for the page
and room for a folder's entries. They take memory as they fill.
