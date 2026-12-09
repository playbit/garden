# 2026-12-09, effects: what a shimmer costs

Step 8 of [the UI system](../ui_plan.md): an effect is a paint of a
fixed catalog, which the compositor draws as a function of the pixel,
four numbers, a seed and the display's tick
([the plan](../ui_plan.md), 3.7). The catalog has one entry, a shimmer.
Before is Garden `b08e6f22`, [the canvas](ui-canvas.md). After is this
change. The same compiler built both.

## The machine

[The baselines'](ui-baseline.md#the-machines) Mac: the M5 Max, no
window, the memory Display at 1280 × 800, 60 frames a second. It was
shared: the one-minute load was between 2.8 and 5.4 at a boot's start.
The tables have the least composite of a boot, as
[the scopes' entry](ui-scopes.md#the-machines) has it and for its
reason: the median of the boots' leasts, then the least and the most.

## The scenes there were

Four compositors beside `tests/scenebench`, 30 rounds, turn and turn
about: before and after, each as it is and with the clock read before
the memory Display's read back ([the baselines'](ui-baseline.md) "draw
alone"). Before ran the bench's nine scenes and after its ten, of which
these are the nine. Microseconds.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 4 (4 to 5) | 4 (4 to 5) | 1,346 (990 to 1,389) | 1,346 (992 to 1,415) |
| 100 rects | 106 (34 to 129) | 107 (26 to 139) | 2,726 (1,387 to 3,501) | 2,884 (2,343 to 3,524) |
| 1,000 rects | 168 (138 to 322) | 173 (149 to 328) | 1,989 (1,741 to 2,898) | 1,976 (1,844 to 2,888) |
| A full-tile image | 14 (11 to 20) | 14 (12 to 20) | 1,610 (1,483 to 1,904) | 1,628 (1,553 to 2,189) |
| 50 lines of 48 glyphs | 330 (126 to 406) | 324 (126 to 413) | 3,082 (1,755 to 3,863) | 3,062 (1,638 to 3,867) |
| 100 shadows of blur 8, corners of 8 | 75 (24 to 95) | 78 (24 to 97) | 3,606 (2,234 to 4,236) | 3,631 (2,288 to 4,285) |
| 100 rects in a group at a half, one picture | 123 (55 to 144) | 124 (51 to 146) | 2,934 (1,624 to 3,605) | 2,914 (1,678 to 3,546) |
| 100 rects in a group with a rounded clip | 82 (24 to 100) | 82 (32 to 104) | 2,736 (1,150 to 3,381) | 2,847 (1,425 to 3,431) |
| 8 groups at a half of two rects that overlap, 8 pictures | 99 (90 to 163) | 97 (88 to 164) | 1,859 (1,747 to 2,558) | 1,886 (1,767 to 2,413) |

No scene is told apart: each pair's medians are within the other's
least and most, and drawn alone within 6 µs of each other. Six rounds
were not enough to say so. A series of six before this one, whose logs
are not kept, had three scenes' medians more after, with the read
back: the shadows 0.84 ms, the group at a half 0.52 and the rounded
clip 0.45. The 30 do not.

What the change adds to a frame with no effect: the painter keeps a
pipeline for each instance of a batch and sets it where it changes,
which for these scenes is never, and the fragment shader's body is a
function its entry point calls with the instance's color.

## A hundred boxes that shimmer

The bench's tenth scene is its second with every box filled by the
shimmer: a wave of 400 units that passes in two seconds. The same 30
boots of the compositor after.

| | 100 rects | 100 rects that shimmer |
|---|---:|---:|
| Draw alone, µs | 107 (26 to 139) | 68 (29 to 81) |
| With the read back, µs | 2,884 (2,343 to 3,524) | 2,302 (1,381 to 2,767) |
| From a present to its frame shown, ms | 15.8 | 31.7 |

**A shimmering box costs the compositor's side what a box of a color
does.** It is one instance of the same 128 bytes in the effect's
pipeline, which a frame binds once for boxes that follow one another.
That the shimmer's figures are the lesser says nothing of the shader:
the two scenes follow different ones in the bench, and a boot's least
composite is the frame the cores were readiest for. What a pixel costs
the GPU is not in these numbers (Not measured).

**While a shimmer shows, what a client presents is shown a tick later**:
31.7 ms from the present to the frame's shown time (the median of the
boots' means, 31.6 to 31.8) where every other scene is at 15.4 to 16.4
before and after. The compositor draws one frame for a tick and has one
in flight (docs/m4.md 4, "The loop"). At rest it draws when a present
comes, and the frame is shown at the next tick. While something runs, a
motion or now an effect, it draws the next tick's frame as soon as the
last was shown, so a present that comes after that waits for the frame
after. The bench presents on each frame's message and always comes
after. This is the memory Display's path. With a window the compositor
holds a refresh's frame for a client that heard of its last one
(`waits`, src/sys/desktop.g); the bench was not run there.

## The first frame of an effect

An entry's pipeline is built when the entry is first drawn (`std.fx`),
so the first frame that shows a shimmer takes longer, once in a
compositor's life. A probe, not kept: `tests.scenefx`'s cell with ten
frames of one box in a target of 128 by 64, each timed from its start
to its pixels read back, the first five of a color and the rest of the
shimmer. Three boots, the one-minute load 2.9. Microseconds.

| Frame | Boot 1 | Boot 2 | Boot 3 |
|---|---:|---:|---:|
| The first, which builds the painter's own pipelines | 16,671 | 16,891 | 17,291 |
| Of a color, the four after | 333 to 438 | 334 to 403 | 303 to 412 |
| The first of the shimmer | 4,795 | 4,840 | 4,809 |
| Of the shimmer, the four after | 321 to 364 | 322 to 365 | 330 to 356 |

**The first frame of a shimmer takes 4.5 ms more**, a quarter of a
tick at 60 frames a second and half of one at 120: a frame that was
near its tick is a tick late, once. Building the entry's pipeline at
the compositor's start would move the 4.5 ms to every boot, with a
shimmer or without. These boots were not the build's first: what the
host keeps of a shader it compiled before was there.

## A pointer move while a shimmer shows

What a person does comes at any time in a tick, and by the same loop
waits for the next tick's frame while something runs. The compositor
times a move's record to the Display's event for the frame that has it
(`input to screen`, [the M5 numbers](m5-step-5-numbers.md)). Beside the
gallery's Effects page, one boot, 100 moves a turn at uneven times,
three turns each way: the shimmer running, then ended by a click on
Answer. The compositor was this change's with two keys added that print
its figures and clear them. The one-minute load was 2.8 to 3.4.
Milliseconds.

| | At rest | A shimmer showing |
|---|---:|---:|
| A move to the screen, mean of 100 | 13.5, 13.6, 13.9 | 23.9, 24.4, 24.4 |
| least | 5.0, 5.0, 5.1 | 16.1, 15.3, 15.3 |
| most | 21.9, 29.6, 21.9 | 32.0, 33.1, 32.7 |
| A move to its frame's present, mean | 5.2, 5.4, 5.2 | 13.3, 13.9, 13.9 |

**A move is on the screen 10.6 ms later while a shimmer shows**, of a
tick's 16.7. At rest the move's frame is drawn when the move comes and
shown at the tick after, half a tick away in the mean and 5 ms of
drawing and reading back before it. With something running the frame for
that tick is drawn already, so the move's is the next: half a tick and a
whole one. A motion costs the same for as long as it runs, a fraction of
a second. A shimmer shows for as long as something waits, so this is the
cost of the step that a person may notice: in Home, by the same loop,
the pointer and the keys would be a frame behind while a line says that
an agent works. A frame drawn later in its tick, or drawn again for what
comes before the tick, would give it back. Neither was tried, and
neither is this step's.

## The display ticks while a shimmer shows

`tests.scenefx` reads what the store says after a frame of how much in
it still moves, which is what the compositor draws the next tick's frame
for: a shimmering box that shows is one, and one with a color of no
alpha, out of the frame's clip, under a group at no opacity, or with
bands as bright as what is between them is none. `tests/ui-gallery.py`
watches the gallery's Effects page through 180 frames and more, two
wavelengths of the kit's shimmer at 60 a second: each frame is other
than the one before it, they are 90 different pictures and no more, the
gallery's cell is waiting throughout and has made no exit more, and the
90 are the same in a second boot. A click on Answer ends the shimmer and
the display rests. A frame of `tests.scenefx` at a set tick hashes to
`132016390` on Metal and in the browser tab.

## The C

Bytes of C, then of the binary:

| Program | C before | C after | Binary before | After |
|---|---:|---:|---:|---:|
| Home | 12,466,990 | 12,566,962 | 1,527,932 | 1,536,772 |
| The compositor | 9,365,522 | 9,464,871 | 789,340 | 797,300 |
| The gallery | 2,324,050 | 2,350,536 | 448,892 | 457,652 |

Home's C is 1,064,526 bytes under what the compiler ends a program at
(`EMIT_CODE_MAX`, 13,631,488). A program that draws has 12,544 bytes
more of static data, 12,464 for the compositor: a pipeline for each of
a batch's 3,072 instances, and 64 for the clock each of its two frames
keeps. A program of the kit has 512 more, eight for each of its 64
kept blocks: Home's is 13,056 more in all, and the gallery's is
15,838,640.

## `tests/hello`

Three boots of the build at this head: 1,135, 1,137 and 1,141 ns a
round trip, 5 to 6 ns a batched op. In the whole suite: 1,144 ns and 5
ns. [The README's row](README.md) is 1,115 to 1,202 ns and 5 to 6 ns.
The change touches nothing that `sv`, the cell runtime or
`tests/hello` is built from.

## Not measured

- What a shimmering pixel costs the GPU. The fragment stage is the
  painter's with a division, a fract, a min, a max and a multiply
  more; no figure here times the GPU, and the memory Display's read
  back hides it.
- A key's time to the screen in Home with a line shimmering and
  without, and a move's with a window: the figures above are of the
  compositor beside a client on the memory Display.
- The tab's own times. The step's tests pass there (headless Chromium
  149), and the frame's hash is the Mac's; no series ran in it.
- A shimmer on a display: a window's surface, 120 frames a second, or
  the Pi. Nobody has looked at one.
- The inspector's picture among a shimmer's frames in a window: the
  frame it is of is drawn a second time and read back, once after each
  change. In the browser tab, at 2,560 by 1,600 pixels, the compositor
  said 13 ms for a picture at rest; no figure is of one among frames.
- What the display's ticking costs in power while a shimmer shows.
