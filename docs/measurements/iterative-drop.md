# 2027-01-01, native G releases owned values without recursion, reserved and touched stack memory and time per drop

Dropping the last reader of a channel drops what its queue holds, and
dropping a finished coroutine what its result holds. The C runtime did that
by calling itself once for each level, on the stack of whichever coroutine
dropped. Now the owners link themselves into a list and one loop empties it.
`RUNTIME_STACK`, which every coroutine's machine stack includes, went from 48
to 24 KiB. "Before" is main at `92a3d4600`.

## What the runtime needs

Bytes of the deepest call chain in the linked objects, as
`tools/native-stack.py` finds it, with other limits compiled in.

| Channels a cell | Before | After |
|---:|---:|---:|
| 48 | 35,168 | 20,928 |
| 96, the limit | 45,248 | 20,928 |
| 152 | 57,008 | 20,928 |
| 250 | 77,584 | 20,928 |

"After" is the same for the web target, and with 250 coroutines in place of
128. The deepest chain is now a receive that reads the events of a Channel
and writes to the store. The drop loop and what it calls need 768 bytes. 24 KiB
leaves 3,648 bytes. A reserve of 20 KiB would need that chain 448 bytes
shorter.

## Stacks reserved and touched

An instrumented runtime counted the stacks the cell had taken and the pages
written in them, at the largest total of each run. Deepest is the highest
mark on any one stack.

| Workload | Stacks | Reserved before | after | Touched before | after | Deepest before | after |
|---|---:|---:|---:|---:|---:|---:|---:|
| Home with drawings, `tests/home-settings.py` | 19 | 2,056 KiB | 1,600 KiB | 552 KiB | 524 KiB | 391,488 | 391,488 |
| `sys.fs` under `tests.fs_wait` | 13 | 3,384 KiB | 3,072 KiB | 556 KiB | 508 KiB | 139,336 | 139,440 |
| One deep coroutine, 100 small at once | 101 | 5,436 KiB | 3,012 KiB | 812 KiB | 408 KiB | 196,448 | 192,320 |

The reserve falls by 24 KiB a stack. Most stacks touch one page less, because
the 4 KiB event that tells of an instance change no longer lies on the stack
of every switch. A small coroutine's stack is 28 KiB, from 52.

## Time

Each figure is the median of 12 boots, turn about, with the range. A boot
reports the least of 40 rounds.

| Nanoseconds | Before | After |
|---|---:|---:|
| Make a channel and drop both ends | 82 (82–83) | 88 (87–88) |
| The same for two, one's reader queued in the other | 262 (261–264) | 281.5 (280–283) |
| Drop a channel with 16 numbers queued, filling included | 249 (248–250) | 254 (250–255) |
| Drop a channel with a Memory capability queued | 2,588.5 (2,262–2,647) | 2,615 (2,316–2,669) |
| Spawn and await a small coroutine | 72.5 (65–91) | 75.5 (69–99) |
| Drop a finished coroutine whose result is a reader | 150.5 (141–182) | 150.5 (144–188) |
| Drop a chain of 90 readers | 3,688 (3,458–3,791) | 3,541 (3,417–3,667) |

A drop that owns nothing else costs about 3 ns more, in all 12 pairs, and a
queued reader adds a few more. The channel of numbers was slower in 11 pairs,
by 2%. A chain costs about 1.6 ns less for each level, in 10 pairs. The ranges
of the other three overlap.

Ten pairs of `tests.ping_pong`, built natively: 68.0 ns before (62.4–79.2)
and 66.4 ns after (60.1–171.3). `tests.ping`: 4,068 ns before (3,610–4,917)
and 3,702 ns after (3,117–4,463).

### tests/hello

Twelve pairs measured 6,814.5 → 6,041 ns for a synchronous round trip and
17.5 → 10.5 ns batched, medians, with ranges of 4,651–11,585 and 4,276–13,338.
Bedrock and `hello.bin` are the same bytes in both builds, so this only shows
how busy the Mac was.

## Size

A program grows by 740 to 870 bytes: the mix 109,960 → 110,792, `sys.fs`
1,067,516 → 1,068,252 and Home 2,812,724 → 2,813,504, instrumented.

## Setup and limits

An Apple M5 Max (Mac17,7), macOS 27.3.1, 16 KiB Mac pages. The Garden VM had
Linux 7.3.3 with 4 KiB pages, four vCPUs and 2,048 MiB, with EL0 cells. Other
builds and VMs kept the load between 100 and 150 throughout, so only
figures taken turn about compare, and none compares with a quiet Mac.
The stack figures are counts. Nothing was run on a Pi.
