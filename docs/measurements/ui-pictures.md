# 2026-12-09, pictures: what an image of a program's own costs

Step 9 of [the UI system](../ui_plan.md): a program shows an image of
its own, sends each one once and lets it go by name when it shows the
next, and one drawn with the program's GPU device is read back and sent
so ([the plan](../ui_plan.md), 3.6). Before is Garden `a1cd21be`,
[the effects](ui-effects.md). After is this change. The same compiler
built both.

## The machine

[The baselines'](ui-baseline.md#the-machines) Mac: the M5 Max, no
window, the memory Display at 1280 × 800, 60 frames a second. It was
shared: the one-minute load was between 3.1 and 8.4 at a boot's start
of the series, and about 4 at the others. The series' table has the
least composite of a boot, as
[the scopes' entry](ui-scopes.md#the-machines) has it and for its
reason: the median of the boots' leasts, then the least and the most.

## The scenes there were

Four compositors beside `tests/scenebench`, 30 rounds, turn and turn
about: before and after, each as it is and with the clock read before
the memory Display's read back ([the baselines'](ui-baseline.md) "draw
alone"). Microseconds.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 5 (4 to 12) | 4 (4 to 12) | 1,339 (977 to 1,791) | 1,346 (1,286 to 1,642) |
| 100 rects | 70 (30 to 119) | 78 (29 to 127) | 2,292 (1,283 to 3,138) | 2,140 (1,132 to 3,197) |
| 1,000 rects | 195 (142 to 308) | 161 (129 to 242) | 2,081 (1,749 to 2,802) | 2,046 (1,771 to 3,012) |
| A full-tile image | 14 (11 to 22) | 14 (11 to 24) | 1,624 (1,508 to 2,309) | 1,618 (1,173 to 1,791) |
| 50 lines of 48 glyphs | 250 (125 to 456) | 214 (130 to 410) | 2,609 (1,632 to 3,650) | 2,410 (1,655 to 3,693) |
| 100 shadows of blur 8, corners of 8 | 54 (24 to 96) | 60 (27 to 97) | 3,022 (2,215 to 4,207) | 3,057 (2,192 to 4,115) |
| 100 rects in a group at a half, one picture | 96 (49 to 148) | 98 (57 to 144) | 2,510 (1,507 to 3,528) | 2,516 (1,563 to 3,605) |
| 100 rects in a group with a rounded clip | 61 (25 to 99) | 60 (23 to 99) | 2,238 (1,345 to 3,360) | 2,320 (1,346 to 3,403) |
| 8 groups at a half of two rects that overlap, 8 pictures | 105 (84 to 171) | 100 (81 to 161) | 1,864 (1,713 to 2,728) | 1,873 (1,702 to 2,699) |
| 100 rects that shimmer | 64 (28 to 83) | 44 (26 to 74) | 1,910 (1,384 to 2,654) | 2,194 (1,406 to 2,882) |

No scene is told apart: each pair's medians are within the other's
least and most. A series of 12 rounds before this one said the same.

What the change adds to a frame that lets nothing go: a compare at a
client's present, of how many resources it has let go.

## A picture, sent and shown

`tests.picturechurn`, a client beside the compositor, shows a picture
in a box of 64 by 32 units, a unit further right in every frame, and
waits for each frame: twelve frames that each show a new picture, the
one before let go, and twelve that show the picture they had. The
compositor says what it spent on each frame. Microseconds: the least of
the twelve, in each of three boots of each compositor, and the
compositor's hash of a new picture as its log has it, the least and the
median of 78 pictures.

| | 512 × 512, 1 MiB | 2560 × 1600, 15.6 MiB |
|---|---:|---:|
| A new picture, draw alone | 168 to 174 | 1,988 to 2,021 |
| The picture it had, draw alone | 41 to 45 | 11 |
| A new picture, with the read back | 3,500 to 3,677 | 5,492 to 5,608 |
| The picture it had, with the read back | 2,814 to 3,903 | 2,888 to 2,960 |
| The compositor's hash of a new picture | 545, 818 | 5,227, 5,263 |

A new picture costs the frame that first shows it its upload, a
texture made and its bytes written to the GPU's ring: 0.13 ms for a
mebibyte and 2.0 ms for a window's worth, 0.13 ms a mebibyte. Before
the frame the compositor hashes the bytes to check the name they were
sent under, in the turn that takes the message: 0.33 ms a mebibyte for
the window's worth. A picture shown again costs what an image does.

The mebibyte's hash is 0.5 to 1.2 ms here and not 0.33, and its frames
are slower than the larger picture's that follow them, 41 µs against 11
for one that shows the picture it had: the compositor's cell had slept
a tick before each, and the larger pictures' work kept it running. A
run of this test that did not wait for its frames had 333 µs for the
mebibyte's hash and 75 µs for its frame. Which of a host's cores the
cell wakes on was not looked at.

The same boot has the client show 400 pictures of 64 by 32, each let
go as the next is shown, a frame each, and none is refused: the
compositor's table of 192 resources never fills. Without a release the
193rd would be refused. Of pictures of 2 MiB that are never let go the
compositor takes 32, a client's 64 MiB, and refuses the next.

## A picture drawn with the GPU, read back

`tests.uipicture`, the `gpu` cell's client with no compositor, clears a
texture with its own device and reads it back into a Memory object
(its `pixels`: a copy to a buffer, a map, and the bytes in the
answer), five times, then hashes the bytes as `send` does.
Microseconds, two boots.

| | 512 × 512, 1 MiB | 2560 × 1600, 15.6 MiB |
|---|---:|---:|
| The read back, the first | 1,265 and 1,429 | 7,944 and 7,966 |
| The read back, the least of five | 410 and 389 | 3,229 and 3,191 |
| The program's hash, the least of five | 326 and 330 | 5,106 and 5,120 |

[The plan](../ui_plan.md) guessed 0.6 ms for a mebibyte and 9 to 20 ms
for a full window of 2560 by 1600, from
[the buffer measurements](m7-a2-wgpu.md). The read back alone is under
that: 0.4 ms and 3.2 ms at the least. A picture so shown costs more
than its read back, though. Each one is hashed by the program and
again by the compositor and uploaded once:

| | 512 × 512 | 2560 × 1600 |
|---|---:|---:|
| Read back, least | 410 | 3,229 |
| The program's hash | 326 | 5,106 |
| The compositor's hash, least | 545 | 5,227 |
| The upload | 130 | 2,010 |
| Together | 1,411 | 15,572 |

A mebibyte is 1.4 ms and a window 15.6 ms, about a millisecond a
mebibyte, of which the two hashes are three fifths. A window's worth
is a whole frame at 60 a second, so a picture read back is for a small
canvas that is sent when it changes. The copy on the GPU and the
texture's render are not in these figures: the texture is cleared.

The sum is not one program's yet. The read back ran in a cell that is
the `gpu` cell's client and the rest beside a compositor, whose clients
have no GPU stream (docs/ui_plan.md, open question 3).

## In the browser tab

One boot of each test in the tab (headless Chromium 149), where the
compositor draws on the window's surface and a frame's figure is its
draw alone. Microseconds.

| | 512 × 512 | 2560 × 1600 |
|---|---:|---:|
| Read back, least of five | 1,333 | 25,925 |
| The program's hash | 6,357 | 99,328 |
| The compositor's hash | 6,357 | 99,335 |
| A new picture's frame, least | 984 | 18,040 |
| The picture it had | 150 | 150 |
| Together | 14,881 | 242,478 |

A hash is 6.4 ms a mebibyte there, 19 times the Mac's, and the two are
six sevenths of what a picture costs: 15 ms for a mebibyte, a quarter
of a second for a window's worth. The tab runs a cell's aarch64 on a
CPU emulator ([web.md](../web.md)), and `lib/sha256.c` hashes with the
SHA-256 instructions of the Arm ARM, which the Mac has in hardware and
the emulator works out in software. That is likely the 19 times, where
the read back is 3 times the Mac's. It was not measured apart.

## The C

Bytes of C, then of the binary:

| Program | C before | C after | Binary before | After |
|---|---:|---:|---:|---:|
| Home | 12,581,477 | 12,650,380 | 1,540,852 | 1,543,284 |
| The compositor | 9,480,169 | 9,552,432 | 798,052 | 802,676 |
| The gallery | 2,350,536 | 2,382,831 | 457,652 | 464,516 |

Home's C is 981,108 bytes under what the compiler ends a program at
(`EMIT_CODE_MAX`, 13,631,488). A program of the kit has 196,608 bytes
more of static data, 16 for each of its 12,288 elements, the 4,096 of
a description and the 8,192 kept: the size in pixels of the picture
an element shows. The gallery's is 196,736 more in all. A compositor
has 1,536 more, eight for each of its 192 resources, which say which
clients let one go, and 56 for its seven clients. `sys.compositor`
has the kit's 4,096 elements too and is 67,136 more, and Home, which
is both, 198,272.

## `tests/hello`

Four boots of the build at this change's code: 1,141, 1,145, 1,147 and
1,167 ns a round trip, 5 ns a batched op.
[The README's row](README.md) is 1,115 to 1,202 ns and 5 to 6 ns.
The change touches nothing that `sv`, the cell runtime or
`tests/hello` is built from.

## Not measured

- A picture drawn with the GPU and shown, in one program: no client of
  a compositor has a GPU stream.
- A series in the browser tab: its figures are one boot's.
- Why a frame after a tick's sleep is slower than one after work.
- The tab's hash with a SHA-256 that uses no instruction of its own,
  which would say whether the emulator's are what cost.
- A picture on a window's surface, or the Pi.
- The copy the GPU makes for a read back of a texture that was drawn
  into by more than a clear.
- A quiet machine: the load is beside the series.
