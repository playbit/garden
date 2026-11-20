# 2026-11-18, Garden Home H2, the kit: a description of 2,000 elements laid out and reconciled

The usual machine (docs/measurements/README.md): Apple M5 Max, macOS
27.2, the Garden image with Linux 7.3.3, 4 KiB host pages, under
Virtualization.framework with nested virtualization, 4 CPUs and
2,048 MiB, the memory display of 1280 by 800 at 60 Hz, each boot on a
clone of the store (`incognito=1`).

The kit, `ui` (src/ui.g, docs/home.md 5), takes a description of the
window by calls, lays it out in four passes over a flat array of
elements, makes the scene nodes, gives them their orders, compares each
with what was last sent and writes a record for each that differs and
each that went. docs/home_plan.md H2's fifth acceptance point asks that
a description of 2,000 elements be laid out and reconciled within a
frame's time, 16.7 ms at 60 Hz.

## Method

`tests.uidemo` (src/tests/uidemo.g) first describes, 21 times, a column
of 666 pressable rows, each an icon and a line of text: 2,000 elements
with the window's root and the column, 1,999 scene nodes, the window's background, which asks for input, among them, each frame
waited for before the next. The first frame's nodes are all new; then
ten frames describe the same; then ten change one row's text each.
`ui.frame` reads the counter at 24 MHz around its three parts: build,
the program's calls; layout; reconcile, the nodes made, ordered,
compared and their records written into the ring, the deletes and the
present. Three boots, one after another, by `garden boot offscreen=1
incognito=1 compositor=0 gateway=1 gpu=2 ...` and `garden load
_build/tests/uidemo.g.bin client`; the ten-frame rows are means, with
the slowest frame's whole.

## Numbers

| frame | build | layout | reconcile | records | whole |
|---|---|---|---|---|---|
| all new | 325 to 346 µs | 21 to 22 µs | 2,267 to 2,351 µs | 1,999 | 2.6 to 2.7 ms |
| the same, mean of 10 | 220 to 231 µs | 24 to 26 µs | 194 to 214 µs | 0 | 0.44 to 0.47 ms; slowest 0.53 to 0.61 |
| one text changed, mean of 10 | 396 to 459 µs | 57 to 65 µs | 452 to 573 µs | 1 | 0.92 to 1.09 ms; slowest 1.32 to 1.49 |

These are of the kit as its pull request leaves it. As first written,
before the review's changes (a text taken into the pool a character at a
time, a node's depth and whether a box hides it kept as it is made), the
all-new frame took 2.2 to 2.6 ms, its reconcile 2,016 to 2,208 µs; the
other two rows were within these ranges.

The compositor drew the all-new frame in 12.7 to 14.3 ms and the next
two in 2.6 to 4.8 ms, its own lines; that is its cost, not the kit's.

## What to take from it

- A description of 2,000 elements costs the kit about half a
  millisecond when nothing changed and 2.7 ms at most when every node is
  new: a sixth of a frame at 60 Hz. The acceptance point is met.
- Reconcile dominates a new frame, 1 µs a node: the record written into
  the ring, 112 bytes and the text, and the node's copy kept for the
  next comparison. Unchanged, it is about 0.1 µs a node.
- The frames that change one text are twice the unchanged ones in every
  part, the program's calls too, which do the same work in both: the
  compositor draws a frame for each of them, on another of the four
  CPUs, while the next is described, and the host's load moves the
  kit's numbers with it. Not measured apart.
- Not measured: a description that nests scroll and clip groups deeply,
  text that wraps over many lines, a ring that fills and waits for a
  frame mid-description (1,999 new nodes take about 290 KB of the 1 MiB
  ring), and the cost of a node's order changing for its siblings,
  which the kit avoids by keeping each node's order where it can
  (src/ui.g, `orders`).
