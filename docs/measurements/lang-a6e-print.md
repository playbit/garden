# 2026-11-09, lang A6e, print builds one buffer and writes it once

`print` evaluates its arguments, then the prelude's printers format them
into one page of static data and one `write` empties it
(docs/lang_plan.md A6e), where A6d's `print` wrote each argument, and a
sign before its digits, with a `WRITE` of its own; a `print` of literals
alone is one `write` of their joined literal. Nothing under `cell/` or
`sv/` changed, so `apps/hello.c` is the control, booted on the same
image between the after boots. The usual machine: Apple M5 Max, macOS
27.2, the Garden image under Virtualization.framework with nested
virtualization, 4 KiB pages, the memory display; each app alone in its
boot, the clicker beside the compositor with `./run.sh compositor=0
input=apps/clicker.input frames=250 _build/apps/compositor.bin
_build/apps/clicker.g.bin`; two boots before and two after for hello and
the clicker, one each for the rest.

| Measure | Before | After |
|---|---|---|
| `apps/hello.g`, exits | 1,001,035 on both boots | 1,001,011 on both boots: the two report lines and the frequency line are 3 `WRITE`s for 27 |
| `apps/hello.g`, sync, ns per round trip | 29,111 and 30,773 | 28,955 and 29,094 |
| `apps/hello.g`, batched, ns per op | 31 and 35 | 31 and 31 |
| `apps/hello.c`, between the after boots | | 28,685 ns sync, 31 ns batched, 1,001,035 exits: within the spread above, as the ring path is unchanged |
| `apps/pingpong.g`, exits | 16 | 5 |
| `apps/fetch.g`, exits | 14 | 6 |
| `apps/actors.g`, exits | 12 | 9 |
| the clicker, exits, `sv`'s count of the cell's doorbells | 674 on both boots | 530 on both boots |
| the clicker's transcript, 14 pointer and 2 key messages and the summary line | | the same lines word for word on both boots; a message's `t` is the script's time plus the boot's start of `sv` (354 ms before, 362 and 358 ms after), as before |
| the font resource | `45c95ab2b1a3d2f4` | `45c95ab2b1a3d2f4` |
| frame 200 | `dc8f576116b3719d` | `dc8f576116b3719d` on both boots |
| the nine states the frames pass through | | the same nine hashes in the same order on both boots; 9 and 12 of 242 frames differ from the boot before by a state beginning a frame earlier or later, 17 between the two after boots, as A6c and A6d measured between boots |
| `lang/test/build_print.g` on the image, exits | 80 under A6d's compiler, its lines interleaved (`main: got producer: sending`) | 12: nine doorbells for its ten `print`s (the 4,207-byte line is two `WRITE`s, the two prints of literals alone one pushed run), the `EXIT`, and the two of every cell's start (`fn main = { exit 0; };` costs 3) |
| the images, `hello.g.bin`, `clicker.g.bin`, `pingpong.g.bin`, `fetch.g.bin`, `actors.g.bin` | 103,344, 132,680, 112,288, 112,528, 112,224 bytes | 103,296, 132,504, 112,336, 112,592, 112,272 bytes; the page of buffer is `.bss`, which the image does not carry |
| `lang/test.sh` | 157 passed | 160 passed: `build_print.g`, `err_arity.g`'s print line, the doc examples |

The clicker's 16 message lines and its summary cost 41 doorbells where
they cost about 185: a pointer line is two `print`s, three with a button,
each one `WRITE`, where each argument was one, eight for the line's head
alone; the rest of the count is the 240 presents and about one `WAIT`
per frame, as A6c measured. Hello's lines went from 27 doorbells to 3
in a count of a million, and its timing is the control's: the sync and
batched numbers sit where the C hello's do on the same boots, since the
ring code did not move. The coroutine apps lose most of their count:
`pingpong`'s two lines were 13 `WRITE`s and are 2. The clicker's `t`
times moved by the boot's start of `sv`, as they do between any two
boots; the frames that differ between boots are the one-or-two-frame
shifts of a state's start that every pair of boots has shown.
