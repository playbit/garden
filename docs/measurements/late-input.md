# 2026-12-29, input that waits for a busy client, input latency and frame time

A message that finds a client's Channel full now waits in a line of the
compositor's ([docs/m5.md](../m5.md#a-client-that-falls-behind)). These
runs compare a client that keeps up, which takes the path it took before
but for one check that nothing waits.

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), 4 KiB Linux
pages, memory display. `tests/inputbench` beside the compositor: 12 and
then 1,000 rects that ask for input, 50 moves and 10 clicks over each.
Ten pairs of boots, the order swapped from pair to pair, on one initramfs
and one GPU service, with only the compositor changed. Main is 3de2bfe86.
Other sessions kept the Mac's load between 129 and 148, so the numbers
compare the two builds and are no record for the machine.

Medians over ten boots of each boot's mean, in µs, with the least and
greatest boot. The last column counts the pairs in which the change had
the lower mean.

| Measure | main | this change | Lower with the change |
|---|---|---|---|
| a record's time to the client's reading of it, 12 rects | 729 (248 to 25,382) | 598 (252 to 1,003) | 6 of 10 |
| the same, 1,000 rects | 671 (303 to 11,319) | 677 (353 to 800) | 5 of 10 |
| a click to the frame that shows it, 12 rects | 13,385 (11,303 to 50,468) | 13,489 (12,803 to 17,225) | 5 of 10 |
| the same, 1,000 rects | 12,803 (12,444 to 66,916) | 12,695 (11,403 to 14,318) | 8 of 10 |
| input to screen | 13,230 (12,430 to 20,518) | 12,644 (11,873 to 13,263) | 8 of 10 |
| input to its frame's present | 4,006 (3,447 to 11,241) | 3,754 (3,292 to 4,477) | 8 of 10 |
| a composite | 3,593 (3,251 to 6,954) | 3,405 (3,235 to 4,175) | 6 of 10 |

The medians differ by less than the boots of one build do. The change has
no reason to be faster, and main's greatest values come from a boot that
the host held up, so read this as no regression. Neither build lost a
message: this client never fell behind.

## What a client that falls behind costs

Each of the seven client slots has a line of 264 places of 232 bytes,
428,848 bytes of zeroed data in all beside the compositor's 93 MB. While
something waits for a client, one coroutine holds one of the cell's 64
data stacks. There is no timer.

| Binary | main | this change |
|---|---|---|
| `compositor.g.bin` | 729,236 bytes | 732,644 bytes |
| `home.g.bin` | 2,690,436 bytes | 2,693,708 bytes |
