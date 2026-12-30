# 2026-12-29, input that waits for a busy client, input latency and frame time

A message that finds a client's Channel full now waits in a line of the
compositor's ([docs/m5.md](../m5.md#a-client-that-falls-behind)). These
runs compare a client that keeps up, which takes the path it took before
but for one check that nothing waits.

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), 4 KiB Linux
pages, memory display. `tests/inputbench` beside the compositor: 12 and
then 1,000 rects that ask for input, 50 moves and 10 clicks over each.
Ten pairs of boots, the order swapped from pair to pair, on one initramfs
and one GPU service, with only the compositor changed. Other sessions kept
the Mac's load between 118 and 137, so the numbers compare the two builds
and are no record for the machine.

Medians over ten boots of each boot's mean, in µs, with the least and
greatest boot. The last column counts the pairs in which the change had
the lower mean.

| Measure | main | this change | Lower with the change |
|---|---|---|---|
| a record's time to the client's reading of it, 12 rects | 812 (522 to 1,436) | 868 (371 to 1,617) | 4 of 10 |
| the same, 1,000 rects | 860 (606 to 1,283) | 839 (421 to 1,171) | 5 of 10 |
| a click to the frame that shows it, 12 rects | 12,778 (11,301 to 15,479) | 12,691 (11,256 to 14,319) | 7 of 10 |
| the same, 1,000 rects | 12,778 (12,447 to 13,964) | 12,690 (12,096 to 12,856) | 8 of 10 |
| input to screen | 12,915 (12,453 to 13,608) | 12,857 (12,540 to 13,391) | 7 of 10 |
| input to its frame's present | 4,047 (3,664 to 4,345) | 3,822 (3,419 to 4,241) | 7 of 10 |
| a composite | 3,216 (3,102 to 3,347) | 3,238 (3,069 to 3,513) | 3 of 10 |

The differences are smaller than the spread between boots of one build.
No message was lost in either build: this client never fell behind.

## What a client that falls behind costs

Each of the seven client slots has a line of 264 places of 232 bytes,
428,848 bytes of zeroed data in all beside the compositor's 93 MB. While
something waits for a client, one coroutine holds one of the cell's 64
data stacks. There is no timer.

| Binary | main | this change |
|---|---|---|
| `compositor.g.bin` | 863,452 bytes | 842,876 bytes |
| `home.g.bin` | 2,820,652 bytes | 2,798,084 bytes |

The code that offers a message to another cell no longer waits, so the
compiler no longer copies it to each call.
