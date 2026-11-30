# 2026-11-07, M5 step 3, routing in the compositor

The cursor, hit testing, enter, leave, move, down, up, the focus and
keys in the compositor, and `apps/clicker` and `apps/typer` with their
scripts (docs/m5.md 4 and 6).
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), memory display.

| Measure | Result |
|---|---|
| apps/clicker.input, 14 events | 14 pointer and 2 key messages, in the order of the script; a record's time within a millisecond of its scripted time (the 300 ms move's at 346 ms, the script's zero at 46 ms); frame 200, the state after every event, `dc8f576116b3719d` on two boots, the clicker's line saying the click's time from its first message to 10 ms so that a boot's frames hash as the last's |
| the same with `frames=250` | every present dumps a PNG for about 20 ms under the lock, which holds the main thread's timers back: the 300 ms move's record at 374 ms, the compositor's turns after a vblank 3 to 34 ms; dumps are for hashes, not timing |
| apps/typer.input, 35 events | 32 key messages, the field "Hello Garden" |
| two clickers, the script in the left tile | the left 14 pointer and 2 key messages, the right none |
| a flood: a click, then 50 moves and 300 presses at one instant | 277 records reached the compositor, 278 messages sent, 241 lost to the clicker's queue of sixteen, counted in the summary; `sv: input: 44 records dropped: the holder was slow` |
| a frame with the cursor | composites 484 to 613 µs minimum, as without it: the arrow is 209 pixels |
| `apps/hello`, `apps/rects` | 29,470 ns per sync round trip, 32 ns per batched op (step 2: 29,307 and 31); rects' frame 1 `a595d1d4f6dd2afa` as in M4 |
