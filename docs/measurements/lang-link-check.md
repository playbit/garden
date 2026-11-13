# 2026-11-13, lang: the check of a value's links, at commit, decode and send

The usual machine (docs/measurements/README.md): Apple M5 Max, macOS
27.2, the Garden image with Linux 7.3.3, 4 KiB host pages, under
Virtualization.framework with nested virtualization, 4 CPUs and
2,048 MiB, the memory display, each run on a clone of the store
(`incognito=1`).

The check a message type's bytes get (lang/cmsg.c; docs/lang.md 3,
"Messages are flat") walks every link of the value and finds the part of
the value it lands on. It ran where bytes come in, at `decode`, a `recv`
across cells, a spawn's arguments and a persistent root's read, and at
`commit` (#144). This change runs it where a value that holds a link
leaves the cell too, for a type that crosses cells: at `send` and a
`select`'s send case, on every channel, `spawn`, `encode` and `store`.

## Method

`src/tests/linkbench.g`, `./run.sh incognito=1
_build/tests/linkbench.g.bin`. Before: the same program built by
`main`'s compiler at b8f4821, which checks at `commit` and `decode` and
not at `send`. After: this change. Three boots of each, turn and turn
about.

Every measurement is a pair of types of the same bytes. `Item` is `rec
key int, next opt link Item`, 16 bytes with the link at 8, each item's
link on the next item and the last's `None`. `Twin` is `rec key int, next
i32`, with 8 where the link is, and its check is its size alone. The
difference between the two is the check.

- **commit:** three persistent roots of 65,000 items, 1,040,000 bytes,
  about the most an entry holds (1,048,495). One is of `Item`s and two
  are of `Twin`s, the second a control of the first. Each is committed
  30 times, the three in another order each round, and each commit is a
  megabyte written into the table and a `COMMIT` with `SYNC`.
- **decode:** 16,000 items, 256,000 bytes, written into a mapped object
  as a peer would write them. They are decoded 200 times as `Item`s and
  200 times as `Twin`s, three passes a boot. That is a quarter of the
  largest root, since a decoded value is on the cell's 1 MiB C stack.
- **send:** 240 items, 3,840 bytes, about the most a message across
  cells holds (`SYS_MSG_MAX`, 4,000), 239 of them linked. They are sent
  and received 20,000 times on a channel of depth 1 in the cell, against
  the same of `Twin`s, three passes a boot.

## Numbers

| Measure | Before | After |
|---|---|---|
| commit of 65,000 links, ms, mean and fastest of 30, a boot each | 12.68 and 11.11; 12.91 and 10.98; 13.06 and 11.03 | 12.99 and 11.17; 12.97 and 10.96; 13.01 and 11.13 |
| commit of 65,000 numbers | 12.42 and 11.06; 12.99 and 11.05; 12.68 and 11.07 | 12.88 and 11.07; 12.77 and 11.09; 12.72 and 11.12 |
| commit of 65,000 numbers, the control | 12.34 and 11.13; 12.34 and 11.01; 12.43 and 11.05 | 12.47 and 11.06; 12.37 and 11.04; 12.53 and 11.11 |
| decode of 16,000 links, µs, nine passes | 32.97 to 34.14 | 33.37 to 34.19 |
| decode of 16,000 numbers, µs | 6.71 to 7.61 | 7.17 to 7.27 |
| send and recv of 240 items, 239 linked, ns, nine passes | 176 to 185 | 581 to 599 |
| send and recv of 240 numbers, ns | 177 to 184 | 180 to 184 |

## What to take from it

- The check costs 1.63 to 1.74 ns a link: 1.63 to 1.69 from decode's
  difference over 15,999 links, a pass at a time, and 1.68 to 1.74 from
  send's over 239. It is the same in a value of 3.8 KB and one of
  256 KB.
- At commit, the largest root's 65,000 links come to 0.106 to 0.113 ms
  by that cost, an estimate: the check was timed on values of 3.8 KB and
  256 KB, not on the megabyte of the root, since a decoded value is on
  the 1 MiB C stack. That is about 1% of a commit, which takes 11.0 to
  13.1 ms (1.03% of the fastest, 10.96 ms). The commits cannot resolve
  it. The fastest of each root agree within 0.2 ms, and the means differ
  by root, between the two roots of numbers by 0.08 to 0.65 ms, the
  plain one always above the control, whichever check runs. The commit
  rows are no before and after of this change, which left commit's check
  as it was (#144); they are the method that could have resolved it. The
  same check runs again at every start, in the root's read.
- At send, a message of 239 links pays about 0.4 µs. Across cells that
  is 0.4% of a round trip (99.6 to 101.5 µs,
  docs/measurements/lang-a7-actors.md), and the receiving cell's `recv`
  pays it again, as before. Between coroutines a value of 239 links is
  3.2 times as long to send and receive, 584 ns for 181. A round trip of
  an `int` is 16.7 to 18.0 ns (the same entry), and a value of a few
  links pays a few nanoseconds more. Before this change a send of links
  cost what a send of numbers did, which is what makes the difference the
  check.

Not measured: a link that lands deep in nested records, where the walk
descends a level a container and tests each field of a `rec` in turn, so
that a link costs more than one into a `fix` of records; the check of a
megabyte, by itself; and `spawn`, `encode`, `store` and a `select`'s
send case, whose check is the one `send` runs.
