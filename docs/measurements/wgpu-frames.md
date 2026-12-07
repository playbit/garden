# 2026-12-07, the GPU queue's frame: what each call of it has, and what a program's C is by it

`std.wgpu.frame` writes a frame into a cell's queue to the GPU cell and
waits for room, `tell` sends the note that is due and `take` reads a
frame that arrived. A function that waits is compiled into each place
that calls it (docs/lang.md, "Scheduler"), and a program calls `frame`,
through `flush`, wherever it sends its batch of commands: at each call
that waits, writes data or presents. The three did all their work in their own
bodies. Now each is as little as waits, a loop, a send and a recv,
around functions that wait for nothing and are compiled once (`framed`,
`write`, `due`, `took`). Before is Garden `7e85f2ed`. After is this
change. The same compiler built both.

## The machine

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800. The Mac's one-minute load was
2.7 to 3.4 through every series. The screen was locked, so no window
drew. Before and after were booted turn and turn about.

## What a program's C is

The compiler holds a program's C in parts with a limit each
(lang/emit.h): its functions are at most 13,631,488 bytes.

| Bytes | Before | After |
|---|---:|---:|
| Home's C | 14,479,630 | 11,411,362 |
| Of it, functions | 13,475,060 | 10,554,581 |
| The compositor's C | 11,781,603 | 8,551,257 |
| Of it, functions | 10,994,796 | 7,911,811 |
| `home.g.bin` | 1,073,908 | 953,556 |
| `compositor.g.bin` | 887,516 | 735,396 |

Home's functions were 156,428 bytes from the limit, and with the states
of [the UI system](../ui_plan.md)'s step 5 on top, 887. Home's
largest function is the display owner's coroutine, 9.1 MB then. In it
the three functions' own statements were 5.3 MB: `tell` 2.7, `take` 1.4
and `frame` 1.3, by the names its checks carry.
A program that draws nothing itself is as it was: `sys.ui_gallery`'s C
is 1,417,033 bytes before and after.

## `tests/scenebench`

Four compositors beside `tests/scenebench`: before and after, each as
it is and with the clock read before the memory Display's read back
([the baselines'](ui-baseline.md) "draw alone"). Microseconds: the
median of the boots' mean composite times, then the least and the
most. The draw alone is two series, of six and of twelve boots each.

| Scene | Draw alone, before | After | Twelve more, before | After | With the read back, before | After |
|---|---:|---:|---:|---:|---:|---:|
| An empty frame | 10 (9–15) | 10 (10–15) | 10 (9–10) | 10 (9–17) | 2,702 (2,661–2,748) | 2,698 (2,675–2,742) |
| 100 rects | 92 (89–101) | 94 (89–136) | 96 (87–110) | 94 (88–105) | 1,731 (1,718–1,738) | 1,734 (1,710–2,015) |
| **1,000 rects** | **224 (204–242)** | **236 (206–238)** | **219 (202–239)** | **224 (198–272)** | 2,078 (2,037–2,096) | 2,064 (2,049–2,115) |
| A full-tile image | 107 (100–130) | 114 (104–149) | 105 (97–147) | 102 (96–127) | 1,878 (1,869–1,905) | 1,890 (1,868–1,923) |
| 50 lines of 48 glyphs | 205 (201–221) | 215 (208–266) | 204 (197–232) | 208 (195–256) | 1,980 (1,955–2,001) | 1,988 (1,963–2,019) |

The first six boots had three of the medians a twentieth higher after,
inside each other's ranges, which is why the twelve more were run: over
those the medians are within a thirtieth of each other, some higher
and some lower. A frame's commands go through a few calls of `frame`, since
the painter batches them, so a call more a frame is not seen.

## Home's first frame

Home booted as the display's owner, the time from the launch to
`home: on screen`, six boots each:

| ms | Median | Range |
|---|---:|---:|
| Before | 700 | 682–711 |
| After | 697 | 694–701 |

## What stayed the same

Every frame: `tests/ui-gallery.py`'s 21 hashes are those of the build
before, the kit's nine tests print the lines and frame hashes they did,
Home's tour through eleven screens leaves every node where it was, and
`tests/scene-motion.py` and the scene's own tests pass.

## Not measured

- A window on the Mac: the screen was locked.
- The web host as a series. The step changes no command and no byte of
  the queue; the gallery comes on screen in headless Chromium 149.
- How long the compiler and clang take over the smaller C.
