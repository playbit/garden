# 2026-11-08, lang A6c, the second app: apps/clicker.g beside apps/clicker.c

The compiler's boot channel (`endpoint T`, its `send` one `MSG_SEND`,
its `recv` the scheduler's first producer of `WAIT`), `decode` with the
checks the compiler generates per message type, `encode`, `sendraw` with
its gift, `store` and `load` into a mapped object, `sha256` and the
integer conversions (docs/lang_plan.md A6c), and `apps/clicker.g`, which
speaks the protocol of cell/scene.h itself. Nothing under `cell/` or
`sv/` changed, so every C image is the same as before and `apps/hello`
is as vzrun step 3 measured it (28,640 ns per sync round trip, 31 ns
batched), said rather than re-measured, since the ring path did not
move. The usual machine: Apple M5 Max, macOS 27.2, the Garden image
under Virtualization.framework with nested virtualization, our kernel
with 4 KiB pages as of vzrun step 3, `thp_anon=2M:always` from `run.sh`,
the memory display, on `main` at d47f093 merged in, whose scripted
records carry the script's own times (7f8c99c) and whose C clicker
counts its frames from the display's period, as the twin does since.
Each run is `./run.sh compositor=0 input=apps/clicker.input frames=250
_build/apps/compositor.bin` and the clicker's image: two boots of the
twin, one of the C clicker, and one of a copy of the twin's C that
prints its scheduler's counters at exit.

| Measure | Result |
|---|---|
| the twin's transcript, 14 pointer and 2 key messages, and its summary line | the C clicker's lines, word for word; a message's time is the script's plus the boot's start of `sv` (353 to 364 ms here), the one thing that differs from boot to boot, for the C clicker as for the twin |
| the font resource | `45c95ab2b1a3d2f4`, the runtime's, from the atlas the twin draws and hashes itself |
| frame 200, the state after every event | `dc8f576116b3719d` on both boots of the twin and on the C clicker's, the hash M5 step 3 recorded |
| the nine states a boot's frames pass through: the tile, the cursor arrived, three clicks and three moves, the empty tile after the exit | every state's hash the same for the twin and the C clicker, on both boots; a state begins one or two frames earlier or later from boot to boot, which is the only difference: 1 of 242 frames between the C clicker and the twin's second boot, 16 between it and the twin's first, 15 between the twin's own two |
| exits, `sv`'s count of the cell's doorbells | 674 for the twin, 674 for the C clicker, on every boot: 240 presents, one `WAIT` per frame but two, and the writes of the transcript |
| `WAIT`s | 238 for 240 frames, 0.99 per frame: the completion queue was empty when the frame's events were needed on every frame but two, where a message had arrived before the present's answer; the same count as before the merge |
| malformed messages, events that were not messages | 0 and 0 |
| from the scripted click to the frame that shows the rect | the `down` message is printed after frame n and frame n + 2 hashes as the turned state, for every click of every boot, the same for the twin and the C clicker; the compositor's own input-to-screen number (M5 step 5) says the same: mean 20.1 and 20.3 ms over the clicks for the twin's two boots, 20.3 for the C clicker's, with a frame about 20 ms here, since every present dumps a PNG |
| the images | `apps/clicker.g.bin` 85,320 bytes, `apps/clicker.bin` 59,960 |
| the sources | `apps/clicker.g` 319 lines, 14,795 bytes, of which the glyph table copied from cell/font.c is 97 lines, 6,764 bytes, so the program itself is 222 lines, 8,031 bytes; `apps/clicker.c` 236 lines, 7,022 bytes, plus the 157 lines, 8,694 bytes of cell/font.c and cell/scene.c's 145 it uses |
| `lang/test.sh` | 148 passed: the 138 of A6b, `build_bytes.g`, `build_bytes_later.g`, `err_bytes.g`, `err_bytes_flat.g`, `fmt_open.g`, the doc examples, and lang.md 2's answering cell, which builds now |

Before the merge, on 5c419e2, a record's time was its delivery's and the
dumps held the script's timer back by up to 20 ms, so the line under the
grid, which rounds a click's time to 10 ms, fell on either side of a
boundary from boot to boot: the C clicker's own two boots then differed in
as many frames (215 of 241) as the C's and the twin's (216), and the two
matched wherever the rounding agreed, frame 200 included. With the
script's times the question is gone.

The twin does what the C does with the same number of exits: every
message is one doorbell either way, and the generated scheduler waits
once per frame as `cell_scene_event` does. Its program is shorter than
the C's by a sixteenth in lines and longer by a seventh in bytes, since
every node is constructed with all 21 fields and every ABI field takes a
conversion; the glyph table it carries is the one piece of the runtime
it could not reach (docs/lang.md 8). The image is 25 KiB larger: the
generated scheduler, the message checks and the frames of a coroutine
program.
