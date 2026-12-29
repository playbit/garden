# 2026-12-27, replacing whole records with slices in native G, ns

**Keeping the old elements costs nothing while the variable's stack stays in
pages it has used.** Past those pages an assignment takes about 5 to 10 ns
more for each 104 bytes of new elements. Native G used to put the new
elements over the old ones, so a slice borrowed before the assignment
changed. They now go behind the old ones, as in the C path.

## The time

A `Note` holds a `str` of 34 bytes and 8 `int`s, so an assignment brings
104 bytes with their padding. The program assigns 20,000 notes to one
variable and takes the least of 15 rounds. Medians of twelve boots of each
binary, turn and turn about, in ns an assignment. The ranges are within
2.5 ns of the median.

One variable for 200 rounds of 100 assignments, 10 KB each:

| Assignment | Before | After | C path |
|---|---:|---:|---:|
| From a call, `x = note i` | 64.0 | 64.0 | 23.1 |
| From a construction, `x = Note { … }` | 16.9 | 13.2 | 7.6 |
| From a call, slices short enough for the header | 43.5 | 38.1 | 15.2 |
| Through a reference, which already kept them | 64.1 | 64.2 | 23.1 |

One variable for all 20,000 assignments, 2 MB:

| Assignment | Before | After | C path |
|---|---:|---:|---:|
| From a call | 63.0 | 73.1 | 31.3 |
| From a construction | 17.7 | 22.6 | 17.0 |
| From a call, slices short enough for the header | 43.2 | 38.0 | 15.9 |
| Through a reference | 76.0 | 73.6 | 32.1 |

The difference between the tables is the cost of new pages.

## The memory

A variable's stack grows by the new elements at each assignment and starts
over with the variable's next lifetime. An assignment takes no other stack,
so a loop cannot run out of the 64. It can fill its stack's 2 GiB, after 20
million of these assignments. A `ref`, a field and the C path already
worked so.

Three variables in the image's main programs are replaced this way. In
`sys.fs`, preparing a record of the membership archive replaces a global
`Candidate` with the record's bytes, up to 64 KiB, and a new policy replaces
`selected`. An archive holds at most 81 records, so those it keeps leave
5 MB at most. One that is prepared and then dropped adds its bytes too.
Home's glyph shaping replaces `dots` when the font's weight changes. Services
built through the C path already grow by as much.

## The size

The compiler builds the same 353 of 360 roots. 53 of them changed, by
−160 bytes of 95.3 MB in all. `sys.fs` and Home lost 96 and 16 bytes.
The compiler itself grew by 2,112.

## Setup and limits

The usual M5 Max Mac with macOS 27.2, 16 KiB host pages. A headless VM with
1,024 MiB and 4 CPUs for each boot, Linux 7.3.3, 4 KiB guest pages, no
nesting. Before is cf17a47b5. Other work ran on the Mac.

The ring, the doorbell, scheduling, faults and mapping are untouched, so
there is no pair of `tests/hello` to measure.
