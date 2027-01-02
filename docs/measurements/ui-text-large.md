# 2027-01-01, field texts of up to 4 MiB, time to the first rows and a key

A field's rows, undone bytes and marked display grow with its text instead
of filling arrays of 64 KiB and 4,096 rows. At the old sizes nothing became
slower. A text as long as Garden's largest source file showed its first rows in
5 ms and took a letter in its middle in 0.33 ms.

M5 Max (Mac17,7), macOS 27.3.1, 16 KiB Mac pages. Garden Linux 7.3.3, 4 KiB
pages, four vCPUs, 2 GiB, EL0 cells, no nesting. Other work kept the Mac at a
load of 200 to 250 on its 18 CPUs, so compare the builds and read no absolute
time as that of an idle Mac. Before is main at a4fd196e3, which has the same
field code as the base of the change.

## At the old sizes

Four alternating pairs of `tests.ui_edit.main`, 65,520 bytes in 819
paragraphs, least and most of the four.

| | Before | After |
|---|---:|---:|
| First view, 80 units high | 995–1,156 µs | 939–1,133 µs |
| Full layout, 1,639 rows | 64–79 ms | 63–94 ms |
| A letter in the last paragraph | 76–92 µs | 77–84 µs |
| A letter in the middle one | 105–127 µs | 123–132 µs |
| A letter with all bytes in one paragraph | 61–74 ms | 67–70 ms |

## Longer texts

Two boots of a probe that is not kept, a field 560 units wide and a view 800
high. The second boot's times are given. A key is the least of five letters.

| Text | Rows | First view | Later frames | A letter in the middle | Row tables |
|---|---:|---:|---:|---:|---:|
| 4,096 bytes | 82 | 4.7 ms | 0 | 53 µs | 5 KB |
| 454,690 bytes | 8,745 | 5.4 ms | 112 | 329 µs | 214 KB |
| 4,190,208 bytes | 80,581 | 64 ms | 1,033 | 2.9 ms | 3 MB |
| 65,520 bytes, one paragraph | 1,009 | 72 ms | 0 | 67 ms | |
| 1,048,576 bytes, one paragraph | 16,133 | 1.2 s | 0 | 1.1 s | |

The unit of layout is still a paragraph, so one without a line feed for a
mebibyte costs a second at every key. Row tables had taken 246 KB in every
program with a field, whatever its text.

## At the end, and after a long edit

`tests.ui_edit.main` once, 3,000,000 bytes in lines of up to 61 bytes, where a full
layout took 2.3 s.

| | Time |
|---|---:|
| The end in view while most rows are estimates, two frames | 13 ms |
| Undo of a Delete of all of it | 14 ms |

Their rows follow in the next frames, 734 for all of the text and the slowest
of them 9 ms. A text that reaches the limit of rows is laid out whole in one
frame, and again at every edit. That takes rows of under four bytes on average.

Each of those frames goes through all rows once, whatever the lines. A probe that
is not kept timed 25 of them in 4 MiB of lines of random lengths. Moving the later
rows for each paragraph instead, as the field did at 64 KiB, took:

| Lines | Width | Paragraphs | Once for each paragraph | One pass |
|---|---:|---:|---:|---:|
| Under 80 bytes | 150 | 103,561 | 221 ms | 14 ms |
| Under 30 bytes | 100 | 270,339 | 1,104 ms | 24 ms |

## A file in the text editor

Four alternating pairs of the [two-program test](../running.md#editing-a-supplied-text-file).
Opening 73 bytes took 346–820 µs before and 424–1,141 µs after, and
saving them through synchronous close 10.2–22.9 ms and 10.3–44.5 ms. The
editor now reads and writes through windows of memory. It opened 3,000,000
bytes in 72–76 ms and saved them in 41–57 ms.
