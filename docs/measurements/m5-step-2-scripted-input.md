# 2026-11-07, M5 step 2, the Input and the scripted path

The Input object and its event, moves coalesced and the rest queued in
`sv`, and `input=<file>` delivering a script's records at their times
(docs/m5.md 3). [Nested KVM on the M5 Max](README.md#november-2026-mac-setups),
memory display. `apps/framebuffer` read its queue once per frame.

| Measure | Result |
|---|---|
| apps/framebuffer.input, ten events over 2.15 s | every record delivered in order with the pointer where the script put it; the script's zero at 58,497 µs of the clock, the 300 ms event's record made at 358 ms, the 2,150 ms one's at 2,208: each within a millisecond of its time |
| a script of 50 moves and 300 key presses at 100 ms, a release at 200 ms | 16 moves delivered, then the latest; 256 presses, then the release; `sv: input: 44 records dropped: the holder was slow` |
| the records' times | `time_ns` is `sv`'s clock when the record was made, 59 ms after the kernel's zero in these runs, which is when `sv` started |
| `apps/hello` | 29,307 ns per sync round trip, 31 ns per batched op (step 1: 31,210 and 33) |
