# 2026-12-09, a GPU stream for a compositor's client: what the ask and the stream cost

Step 9 of [the UI system](../ui_plan.md), its last part: a compositor's
client asks for a GPU stream of its own, the `gpu` cell makes one at
the compositor's word ([m7.md](../m7.md), 4), and the gallery draws its
image with it. Before is Garden `8f7eb2ff`,
[images of a program's own](ui-images.md), where no client of a
compositor has a stream. After is this change.

## The machine

[The baselines'](ui-baseline.md#the-machines) Mac: the M5 Max, no
window, the memory Display at 1280 × 800. It was shared: the
one-minute load was between 2.7 and 3.5 through the series below, and
between 4.4 and 7.0 through an earlier one that is named where it is
used. A figure is the median of eight boots, then the least and the
most, in microseconds.

## The ask and the stream

`tests.gpuask` beside the compositor and the `gpu` cell.

| | |
|---|---:|
| The ask, answered with the stream's two ends | 159 (151 to 210) |
| A second ask, which the compositor refuses itself | 36 (22 to 40) |
| The stream's queues, an adapter and a device | 9,067 (8,725 to 12,532) |
| A texture of 64 × 32 cleared and read back, the first time | 5,351 (5,259 to 5,734) |
| The least of five | 287 (263 to 300) |
| The gallery's image, 256 × 160, drawn by its shader and read back, the first time | 1,328 (1,241 to 1,481) |
| The least of four | 369 (344 to 380) |
| The same image filled by the program | 40 (37 to 41) |

The ask is three messages and a Channel made: the client's to the
compositor, the compositor's note to the `gpu` cell, and the grant from
the `gpu` cell to the client. A program asks once in its life. The test
asks after the compositor has answered an INFO. Asked before that, the
ask waited for the compositor's start: 20 ms in the one boot that timed
it so.

What follows the ask is what `std.wgpu.connect` and a device take. It
was not compared with a client that init named.

The gallery's image costs nine times its fill when the GPU draws it,
369 µs against 40. A picture that small and that simple is there to
show the path. What an image costs after its read back is in
[the images' entry](ui-images.md): a millisecond a mebibyte.

## The `gpu` cell hears a close by credit

Init says when a client it named is gone. Of a client made at another's
word nobody says so, and a cell that stands on a Channel is not told
that it closed ([mailbox.md](../mailbox.md), 4). So the `gpu` cell takes
such a client's notes by credit. Four `gpu` cells beside the same
`tests.gpuask`, turn and turn about: one that stands on the Channel,
which never hears the close and never ends, and ones that keep one, two
and eight credits out.

| The `gpu` cell | The clear and its read back, least | The gallery's image, least |
|---|---:|---:|
| Stands, and hears no close | 284 (267 to 294) | 347 (325 to 382) |
| One credit | 284 (257 to 301) | 397 (391 to 403) |
| Two credits | 286 (259 to 315) | 381 (338 to 448) |
| Eight credits, as it is | 287 (263 to 300) | 369 (344 to 380) |

With one credit the image's draw took 50 µs more, in every boot. The
earlier series, at the higher load, had 408 (378 to 447) against 368
(332 to 454) for one credit and none. The clear shows nothing either
way. The likely reason is that a client's second note waits for the
`gpu` cell's next doorbell, where a cell that stands has it in its
completion queue at once, so that what the note says of the client's
queue reaches the host a turn later. It was not measured apart.

Eight credits leave 22 µs, inside the boots' spread. They were not
looked into.

## In the browser tab

One boot of `tests.gpuask` in the tab (headless Chromium 149).
Microseconds.

| | |
|---|---:|
| The ask | 78 |
| The second ask | 39 |
| The stream's queues, an adapter and a device | 566 |
| A texture of 64 × 32 cleared and read back, the first and the least of five | 98 and 93 |
| The gallery's image drawn and read back, the first and the least of four | 483 and 379 |
| The same image filled by the program | 1,517 |

The tab runs a cell's aarch64 on a CPU emulator
([web.md](../web.md)), so the fill is 38 times the Mac's, and the GPU
draws the image in a quarter of the fill's time. The shader's bytes are
the fill's there too.

## The C

Bytes of C, then of the binary. Before is
[the images' entry](ui-images.md). After has the change to the
language's runtime that this one is built on
([lang.md](../lang.md), `sendraw` with a sending handle).

| Program | C before | C after | Binary before | After |
|---|---:|---:|---:|---:|
| Home | 12,654,689 | 12,704,551 | | |
| The compositor | 9,556,743 | 9,601,607 | 803,364 | 810,916 |
| The gallery | 2,387,245 | 2,958,292 | 465,260 | 537,956 |

Home's C is 926,937 bytes under what the compiler ends a program at
(`EMIT_CODE_MAX`, 13,631,488). The gallery has `std.wgpu` now. Home's
binary is left out: the images' entry has a scratch build's, and the
image's own is 1,032,164 bytes at this change.

## `tests/hello`

Six boots of the build at this change's code: 1,126, 1,131, 1,132,
1,134, 1,138 and 1,148 ns a round trip, 5 to 6 ns a batched op.
[The README's row](README.md) is 1,115 to 1,202 ns and 5 to 6 ns. The
change touches nothing that `sv` or `tests/hello` is built from.

## Not measured

- The same work on a stream of a client init named, beside a minted
  one.
- What the 22 µs with eight credits are, and the one credit's 50 apart
  from the rest of a turn.
- A series in the browser tab: its figures are one boot's.
- The `gpu` cell with every place held by a client that draws.
- The ask from a program that draws its window meanwhile: the kit's
  ask waits with the window's messages unread
  ([home.md](../home.md)).
- A window's surface, the Pi, a quiet machine.
