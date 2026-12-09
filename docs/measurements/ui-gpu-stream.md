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
one-minute load was between 4.0 and 6.4 through the series below. A
figure is the median of eight boots, then the least and the most, in
microseconds.

## The ask and the stream

`tests.gpuask` beside the compositor and the `gpu` cell.

| | |
|---|---:|
| The ask, answered with the stream's two ends | 165 (149 to 198) |
| A second ask, which the compositor refuses itself | 35 (21 to 45) |
| The stream's queues, an adapter and a device | 9,484 (8,433 to 10,260) |
| A texture of 64 × 32 cleared and read back, the first time | 5,192 (5,080 to 5,342) |
| The least of five | 274 (265 to 286) |
| The gallery's image, 256 × 160, drawn by its shader and read back, the first time | 1,343 (1,190 to 1,489) |
| The least of four | 360 (347 to 401) |
| The same image filled by the program | 38 (37 to 40) |

The ask is three messages and a Channel made: the client's to the
compositor, the compositor's note to the `gpu` cell, and the grant from
the `gpu` cell to the client. A program asks once in its life. The test
asks after the compositor has answered an INFO. Asked before that, the
ask waited for the compositor's start: 20 ms in the one boot that timed
it so.

What follows the ask is what `std.wgpu.connect` and a device take. It
was not compared with a client that init named.

The gallery's image costs nine times its fill when the GPU draws it,
360 µs against 38. A picture that small and that simple is there to
show the path. What an image costs after its read back is in
[the images' entry](ui-images.md): a millisecond a mebibyte.

## The `gpu` cell hears a close by credit

Init says when a client it named is gone. Of a client made at another's
word nobody says so, and a cell that stands on a Channel is not told
that it closed ([mailbox.md](../mailbox.md), 4). So the `gpu` cell takes
such a client's notes by credit, and asks for a credit again, with a
doorbell, at the end of each turn that took a note. Four `gpu` cells
beside the same `tests.gpuask`, turn and turn about, in the boots of the
series above: one that stands on the Channel, which never hears the
close and never ends, and ones that keep one, two and eight credits out.

| The `gpu` cell | The clear and its read back, least | The gallery's image, least |
|---|---:|---:|
| Stands, and hears no close | 287 (263 to 295) | 355 (331 to 376) |
| One credit, as it is | 274 (265 to 286) | 360 (347 to 401) |
| Two credits | 273 (238 to 283) | 366 (335 to 387) |
| Eight credits | 275 (263 to 305) | 352 (334 to 393) |

Nothing separates one credit from more. For the image each figure is
inside the others' spread, the standing cell's too, and for the clear
each credit's is inside the other credits' and under the standing
cell's. So the cell keeps one credit out, which is what hearing the
close takes.

The doorbell is what makes one enough. A `gpu` cell that asked for the
credit again without one, so that the request waited for the cell's
next call, was measured in an earlier series: with one credit the
image's draw took 397 (391 to 403) against 347 (325 to 382) for a cell
that stands, 50 µs more in every boot, since the client's next note
waited for that call too.

## In the browser tab

One boot of `tests.gpuask` in the tab (headless Chromium 149).
Microseconds.

| | |
|---|---:|
| The ask | 95 |
| The second ask | 39 |
| The stream's queues, an adapter and a device | 615 |
| A texture of 64 × 32 cleared and read back, the first and the least of five | 99 and 94 |
| The gallery's image drawn and read back, the first and the least of four | 536 and 381 |
| The same image filled by the program | 1,517 |

The tab runs a cell's aarch64 on a CPU emulator
([web.md](../web.md)), so the fill is 40 times the Mac's, and the GPU
draws the image in a quarter of the fill's time. The shader's bytes are
the fill's there too.

## The C

Bytes of C, then of the binary. Before is
[the images' entry](ui-images.md). After has the change to the
language's runtime that this one is built on
([lang.md](../lang.md), `sendraw` with a sending handle).

| Program | C before | C after | Binary before | After |
|---|---:|---:|---:|---:|
| Home | 12,654,689 | 12,677,796 | | |
| The compositor | 9,556,743 | 9,572,929 | 803,364 | 809,180 |
| The gallery | 2,387,245 | 2,958,292 | 465,260 | 537,956 |

Home's C is 953,692 bytes under what the compiler ends a program at
(`EMIT_CODE_MAX`, 13,631,488). The gallery has `std.wgpu` now. Home's
binary is left out: the images' entry has a scratch build's, and the
image's own is 1,030,228 bytes at this change.

## `tests/hello`

Six boots of builds of this change's code: 1,095, 1,100, 1,100, 1,113,
1,115 and 1,119 ns a round trip, 5 ns a batched op.
[The README's row](README.md) is 1,115 to 1,202 ns and 5 to 6 ns. The
change touches nothing that `sv` or `tests/hello` is built from.

## Not measured

- The same work on a stream of a client init named, beside a minted
  one.
- A client that sends several notes inside one turn of the `gpu`
  cell, where more credits than one could tell.
- A series in the browser tab: its figures are one boot's.
- The `gpu` cell with every place held by a client that draws.
- The ask from a program that draws its window meanwhile: the kit's
  ask waits with the window's messages unread
  ([home.md](../home.md)).
- A window's surface, the Pi, a quiet machine.
