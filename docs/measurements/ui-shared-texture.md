# 2026-12-09, shared textures: what a picture a program draws costs to pass

Step 9 of [the UI system](../ui_plan.md), its second half: a canvas
shows a texture its program draws with its own GPU device, and the
host passes each picture from the program's device to the
compositor's on the GPU ([the mechanism](../m7.md#6-vzruns-side),
"Shared textures"). Before is Garden `168cdc13`,
[the backdrop](ui-backdrop.md), which `main` has as `53661b82`. After
is this change on it. The same compiler built both.

## The machine

[The baselines'](ui-baseline.md#the-machines) Mac: the M5 Max, no
window, the memory Display at 1280 × 800, 60 frames a second. It was
shared and busy: the one-minute load was 20 to 52 at the boots'
starts. So the tables have the least of a boot, as
[the scopes' entry](ui-scopes.md#the-machines) has it and for its
reason, and a mean is said to be one under that load.

## A picture's pass

A scratch program, not in the tree: a compositor's client that draws a
shared texture with its own device, one clear a picture, and a canvas
that shows it. At each of three sizes it presents 120 pictures, each
after the frame of a present of its scene, then 120 back to back on a
texture made anew. `vzrun` times each pass from where it takes the
`GPU_PRESENT` off the ring to where it submits the copy out on the
compositor's queue, which is when Metal has said the copy in is done.
The copy out's own time on the GPU is not in it: the compositor is
told then and draws at its next tick. Three boots, microseconds.

| Texture | Bytes | The program's `present`, mean | To the copy out, least | To the copy out, mean |
|---|---:|---:|---:|---:|
| 256 × 160 | 0.3 MiB | 16 to 23 | 391 to 495 | 694 to 1,139 |
| 1,280 × 800 | 7.8 MiB | 15 to 18 | 341 to 561 | 761 to 832 |
| 2,560 × 1,600 | 31.3 MiB | 14 to 21 | 541 to 1,097 | 1,155 to 1,181 |

- **The program waits for nothing.** A present is a frame of 16 bytes
  into its queue, some 20 µs with the batch before it. The longest of
  the 1,080 was 352.
- **Every picture a frame apart was passed**, 121 of 121 in each of
  the nine series, and the display drew a frame at every tick
  meanwhile.
- **A picture of a whole 2,560 by 1,600 display reaches the
  compositor in about a millisecond**, and of the compositor's and
  the program's CPU it takes nothing a pixel. The read back it
  stands beside costs the program 3.2 ms at that size at the least
  and both sides a hash, 0.33 ms a mebibyte each, with a description
  made and a resource sent for each picture
  ([what an image costs](ui-images.md)).
- **Back to back, the last picture arrives and most between do not.**
  120 presents were in the queue in 0.4 to 0.8 ms. Of the 121, 6 to 12
  were passed, fewer for a larger texture, and the display drew 3 or
  4 frames. One picture is under way at a time and a present that
  comes meanwhile is passed after it, as the texture is by then.

## The spike

Before any of it was written, a program of two Dawn devices on one
Metal adapter, as two streams of `vzrun` have, passed pictures through
an IOSurface both import as shared texture memory. It is not in the
tree. It found:

- The pinned Dawn package does it, for RGBA16Float and BGRA8Unorm: of
  24 pictures at each of 64 × 64, 1,280 × 800 and 2,560 × 1,600 no
  pixel was wrong. The two copies were encoded and submitted in 17 to
  51 and 11 to 16 µs, and done on the GPU 362, 452 and 1,176 µs after
  the present began at the medians for RGBA16Float.
- **The fences order the copies.** Of 60 pictures presented back to
  back with Dawn's shared fences, none was another than the one sent.
  Without them, the control, all 60 were.
- **A copy out submitted at the present holds up what its queue is
  given after it**, for as long as the other device's frame takes: the
  showing device's own small draw was done 2,351 µs after it was
  submitted at the median and 19,132 at the most, beside a drawing
  device's frame of 3 ms. Submitted when the copy in is done, it was
  done in 265 µs, as with no present at all. That is why `vzrun`
  submits the copy out from Metal's word that the copy in is done.

In the browser the same picture, through a canvas on no page, was bit
for bit what was drawn, and a pass of 2,560 × 1,600 took 1.8 ms. The
tree's web host passes every picture of `tests.gpushare` and of the
gallery's Live page. Its times are not taken: a cell's clock counts
instructions there.

## The scenes there were

Four compositors beside `tests/scenebench`, six rounds, turn and turn
about: before and after, each as it is and with the clock read before
the memory Display's read back ([the baselines'](ui-baseline.md) "draw
alone"). The median of the boots' least composite, then the least and
the most of them. Microseconds.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 10 (10 to 13) | 12 (10 to 13) | 1,697 (1,556 to 1,841) | 1,716 (1,196 to 1,967) |
| 100 rects | 55 (49 to 62) | 56 (48 to 65) | 1,766 (1,695 to 2,111) | 1,816 (1,588 to 2,475) |
| 1,000 rects | 208 (191 to 224) | 210 (184 to 234) | 2,319 (2,196 to 2,614) | 2,164 (1,999 to 3,112) |
| A full-tile image | 24 (20 to 28) | 26 (22 to 29) | 2,000 (1,879 to 2,121) | 1,888 (1,701 to 2,416) |
| 50 lines of 48 glyphs | 164 (146 to 179) | 171 (157 to 182) | 2,105 (2,011 to 2,610) | 2,036 (1,895 to 2,625) |
| 100 shadows of blur 8, corners of 8 | 43 (40 to 50) | 42 (35 to 50) | 2,732 (2,590 to 2,904) | 2,692 (2,425 to 2,878) |
| 100 rects in a group at a half, one picture | 68 (61 to 72) | 63 (56 to 79) | 2,096 (1,683 to 2,627) | 2,112 (1,900 to 2,198) |
| 100 rects in a group with a rounded clip | 44 (44 to 49) | 46 (41 to 52) | 1,865 (1,735 to 2,330) | 1,880 (1,355 to 2,058) |
| 8 groups at a half of two rects that overlap | 139 (102 to 168) | 126 (107 to 178) | 2,144 (1,968 to 2,702) | 2,194 (1,861 to 2,364) |
| 100 rects that shimmer | 51 (44 to 58) | 50 (42 to 57) | 1,782 (1,478 to 2,327) | 1,690 (1,499 to 1,932) |
| 100 rects under glass of 320 by 200, blur 8 | 80 (71 to 100) | 87 (71 to 104) | 2,237 (1,839 to 2,458) | 2,231 (1,761 to 2,588) |
| 100 rects under glass over the tile, blur 24 | 89 (84 to 113) | 80 (70 to 101) | 2,676 (2,138 to 2,900) | 2,682 (2,254 to 2,867) |
| 100 rects under 8 panes of glass, blur 8 | 247 (208 to 313) | 236 (224 to 323) | 3,847 (3,529 to 4,029) | 3,739 (3,420 to 4,164) |

Before and after are not told apart: every scene's ranges overlap, and
the medians differ either way. A scene with no canvas that shows a
texture has one more test a canvas and a walk of 28 empty places a
frame.

## What a program's C is

The compiler holds a program's functions in at most 13,631,488 bytes
of C (lang/emit.h), and a function that waits is compiled into each
place that calls it ([the GPU queue's frame](wgpu-frames.md)). Bytes
of a program's whole C.

| | Before | With `flush` a loop of `frame` | After |
|---|---:|---:|---:|
| Home | 13,278,451 | 13,594,984 | 13,308,934 |
| The compositor | 9,693,917 | 9,993,382 | 9,693,538 |
| The gallery | 3,071,529 | 3,263,718 | 3,218,279 |

A `GPU_SHARE` or a `GPU_PRESENT` stands in the batch among the
commands, so `flush` sends several frames where it sent one. As a
loop around `frame`, which waits, it cost Home 317 KB, and Home's whole
C, which its functions are a part of, stood 36 KB under the limit for
the functions. Now it waits once, for the room all its frames take,
and a function that waits for nothing writes them: 30 KB for Home,
which is the scene's new record and the canvases' textures, and the
compositor is as it was. The gallery's 147 KB is its Live page.

The change was then merged with `main` at `98aa30bf` and had its
review's first round of fixes. On that `main` and with the change:
Home 13,254,767 and 13,286,057, the compositor 9,688,965 and
9,689,450, the gallery 3,050,175 and 3,196,775. The compositor's
binary is 827,852 bytes, where `main`'s is 824,844.

## `tests/hello`

`sv`, `tests/hello` and the cell runtime's objects are byte for byte
what `main` builds (`c92717f3`): the SHA-256 of `_build/sv`, of
`_build/tests/hello.bin` and of each object under `_build/obj/cell` is
the same before and after, so a round trip passes through the same
code. Three boots each in one sitting: on `main` 1,241, 1,198 and
1,184 ns a synchronous NOP and 5 to 6 ns a batched one, the Mac's
one-minute load at 46 to 49; after, 1,300, 1,309 and 1,272 ns and 6,
the load at 68. The difference is the Mac's.
