# 2026-12-07, the client library: what a description costs, and what a list and a kept block save

Step 4 of [the UI system](../ui_plan.md): `std.ui`'s containers take
their children as blocks, a box's size stays within a minimum and a
maximum, a box with a curve is a group of its own that comes in and
goes out, a list describes its rows in view and a block is kept by a
version. Before is Garden `7cfa0f9a`, [motion](ui-motion.md) with its
review's fixes. After is this change. The same compiler built both,
and both ran beside the same compositor: the step changes the program's
side only.

## The machine

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800. The Mac's one-minute load was
2.4 to 3.1 through every series. Before and after were booted turn and
turn about.

## A description of 2,000 elements

`tests.uidemo`, as in [the kit's first entry](home-kit.md): 666
pressable rows, each an icon and a line of text, 2,000 elements and
1,999 scene nodes. Three boots each, medians with the range:

| µs | Build | Layout | Reconcile | Whole |
|---|---|---|---|---|
| All new, before | 224 (218–227) | 37 (35–38) | 392 (355–404) | 653 |
| All new, after | 269 (265–269) | 45 (44–48) | 499 (499–536) | 813 |
| The same, mean of 10, before | 213 (209–213) | 34 (34–34) | 161 (160–161) | 408 |
| The same, mean of 10, after | 262 (259–266) | 43 (43–43) | 187 (186–189) | 492 |
| One changed, mean of 10, before | 212 (208–213) | 34 (34–34) | 153 (152–154) | 399 |
| One changed, mean of 10, after | 266 (262–266) | 42 (42–42) | 177 (176–177) | 485 |

A description that uses nothing of the step costs **a fifth more: 84 µs
over 2,000 elements**, 42 ns an element.

- **Build, 24 ns an element more.** A `Box` has eight more numbers (a
  minimum and a maximum each way, and where the box comes in from and
  goes out to), 64 bytes that each call fills, passes and stores, and
  an element two sums and four flags for the shares. G passes a record
  to a function by value and does not lend a parameter, so a box is
  copied twice on its way into the description.
- **Layout, 4 ns.** The heights are a pass of their own before the
  places, which a parent's alignment needs when a child's share stopped
  at its maximum.
- **Reconcile, 13 ns** on a description that sends nothing: each node
  asks whether it moves, comes in, or has an id an exit left. The first
  version of this step kept a node's records in a buffer of four and
  cost 28 ns; they go through one loop now.
- The lists' own numbers are in a table of the description's lists, not
  in every element: that was 11 ns of the build.

## A list

`tests.uilibrary` describes a list of 10,000 rows, 240 units high with
rows of 24, scrolled to row 5,000: the block is run for 27 rows, and
the description, its layout and its comparison take **8 to 9 µs** over
six boots. The 4,096 elements a description may have do not hold
10,000 rows any other way. The gallery's list runs its
block for 44.

Home's source browser describes its columns as lists. The scene's nodes
after each click of a tour through Source, `std`, `std.base58`, its
`encode` and the root's `digit`, on a store seeded with the source
graph of `7cfa0f9a`:

| Screen | Nodes before | Nodes after |
|---|---|---|
| Source | 400 | 169 |
| `std` | 585 | 326 |
| `std.base58` | 524 | 265 |
| `std.base58.encode` | 613 | 354 |
| `digit` | 433 | 202 |

Every node with a part in view is where it was, but for the root
column's scroll group, which starts under the button that now stays.

## Home's first frame

Home booted as the display's owner on a clone of the seeded store, the
time from the launch to `home: on screen`, four boots each:

| ms | Median | Range |
|---|---|---|
| Before | 513.6 | 482.3–514.9 |
| After | 517.0 | 511.8–523.3 |

The same within the boots' spread.

## Home's C

Home's program is 14,479,630 bytes of C where it was 14,121,088. The
compiler holds a program's C in three parts, each with its own limit
(lang/emit.h): 2 MiB of types, 1 MiB of declarations and 13 MiB of
code. Home's code is close to its 13: a version of this step that was
26,000 bytes larger in the gallery did not compile for Home. What costs
is code that is compiled into each place that calls it: a function that
takes a block, with the block, and a function that sends or waits. The
step gave back about 250,000 bytes by leaving one such place where
there were several: the kit's write of a record to the ring (one loop
that flushes, for a put and a delete) and the host's refusal of a
record (one, after a function that says why). The limit was the next
thing Home met: [the GPU queue's frame](wgpu-frames.md) gave it three
megabytes of room the same day.

## Not measured

- A window on the Mac: the screen was locked, as for the entries before
  this one.
- What a kept block saves in Home. The gallery's kept blocks are
  described once in any number of descriptions, and `tests.uilibrary`
  counts it; Home's kept block is a function's code, whose cost is the
  lookup of each word among the node's references, and no series was
  run of it.
- The web host as a series: the step changes no command of the GPU and
  no record of the scene. Home, the gallery and `tests.uilibrary` ran
  there once each in headless Chromium 149; the list's description is
  136 µs in the tab.
