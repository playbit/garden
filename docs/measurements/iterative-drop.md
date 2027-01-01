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
| 96, the limit then | 45,248 | 20,928 |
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

An idle M4 Pro. Medians of 12 boots, turn about, with the range. For the
drops a boot reports the least of 40 rounds.

| Nanoseconds | Before | After | Slower in |
|---|---:|---:|---:|
| Make a channel and drop both ends | 64 (61–67) | 69 (67–73) | 12 |
| The same for two, one's reader queued in the other | 207.5 (203–224) | 221 (210–230) | 9 |
| Queue 16 numbers and drop the channel | 199 (194–209) | 214 (207–225) | 12 |
| Queue a Memory capability and drop the channel | 2,192 (2,178–2,228) | 2,200 (2,180–2,214) | 7 |
| Spawn and await a small coroutine | 62 (55–68) | 64 (59–87) | 9 |
| Drop a finished coroutine whose result is a reader | 133 (114–150) | 137 (123–145) | 7 |
| Drop a chain of 90 readers | 3,000 (2,959–3,042) | 2,708 (2,625–2,792) | 0 |
| A round trip in `tests.ping_pong`, built natively | 50.7 (49.5–65.7) | 50.8 (48.8–52.0) | 5 |
| A round trip in `tests.ping`, built natively | 2,911 (2,745–3,139) | 2,898 (2,800–3,043) | 4 |

A drop that owns nothing else costs 2 to 3 ns more. Filling a queue with 16
numbers and dropping it costs 15 ns more, 8%. The two drops account for about
5 of those, and the cause of the rest was not looked for. A chain costs 3 ns
less for each level. A round trip between coroutines or cells costs the same.

### tests/hello

Bedrock and `hello.bin` are the same bytes in both builds, so there is one
figure: 1,019 ns for a synchronous round trip and 5 ns batched, medians of
three boots on the idle M4 Pro.

## Size

A program grows by 740 to 870 bytes: the mix 109,960 → 110,792, `sys.fs`
1,067,516 → 1,068,252 and Home 2,812,724 → 2,813,504, instrumented.

## Setup and limits

The stack figures are counts, taken on an Apple M5 Max (Mac17,7) with macOS
27.3.1, and the times on an Apple M4 Pro with a load below 2. Both have 16 KiB
Mac pages. The Garden VM had Linux 7.3.3 with 4 KiB pages, four vCPUs and
2,048 MiB, with EL0 cells. Nothing was run on a Pi.
