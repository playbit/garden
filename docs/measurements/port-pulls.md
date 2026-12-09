# 2026-12-09, the agent port's bulk bytes, MB/s

How fast the agent port (docs/m6.md 2) moves a long record, each way,
with nothing but the gateway behind it, and what two changes to its ends
do to that:

- **Pulls.** The gateway took the port's messages one credit at a time.
  It now pulls as many at once as are sure to hold nothing but the rest
  of the record it is assembling, 16 at most (apps/gateway.c,
  `port_pulls`).
- **Sockets.** Each Unix socket on the Mac's side of the port holds
  `AGENT_RECORD_MAX` bytes each way, where macOS gives a Unix stream
  socket 8 KiB (`net.local.stream.sendspace`): the client's connection,
  at both ends, and the pair between `vzrun` and the console port
  (host/macos/agentport.swift, host/macos/cli/port.swift).

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), 1:16 to
1:22 PM PT, load average 6.7 to 12.7 from other sessions' compiles, no
other Garden VM running, `incognito=1`. Before: `main` at d4a97552. Both
builds' `vzrun`, `garden`, initramfs and gateway were kept side by side
and booted turn and turn about; every run completed. MB is 1e6 bytes.

## The port alone

`tests/portbench.py` on the agent socket of an instance with a
compositor, the gateway, the GPU's cell and `tests/inputbench`, no
window (the recipe is in the script). In: records of a type the gateway
does not know, which it answers with an `ERROR` of 24 bytes once the
whole payload is reassembled. Out: `ROWS` of a kept `SHOT`, 102 rows of
the picture, 1,044,480 bytes, which the gateway copies from its own
buffer into one `PIXELS`. Each boot: 2,000 pings, three passes of 128
records of 1 MiB in, three of 128 `ROWS` out, 512 records of 64 KiB and
2,000 of 4,000 bytes in. Ten boots a configuration in two sittings of
five rounds; medians, with the least and the most. "Pulls" is the new
gateway behind `main`'s `vzrun` and a client with 8 KiB buffers,
"sockets" `main`'s gateway behind the new `vzrun` and a client with
1 MiB buffers.

| Measure | `main` | Pulls alone | Sockets alone | Both |
|---|---|---|---|---|
| In, 1 MiB records, MB/s, 30 passes | 274 (242–346) | 345 (320–524) | 374 (320–441) | 1,072 (756–1,343) |
| the same, µs per 4,000 bytes | 14.61 | 11.59 | 10.70 | 3.74 |
| Out, 1,044,480-byte records, MB/s, 30 passes | 398 (309–619) | 372 (296–608) | 1,163 (575–1,231) | 1,131 (620–1,242) |
| the same, µs per 4,000 bytes | 10.05 | 10.75 | 3.44 | 3.54 |
| In, 64 KiB records, MB/s, 10 passes | 235 (185–308) | 243 (209–367) | 300 (256–351) | 427 (309–498) |
| In, 4,000-byte records, µs a record, 10 passes | 84.5 (63.5–97.0) | 82.5 (54.6–96.3) | 84.1 (72.7–108.3) | 82.8 (62.3–116.5) |
| `PING` to `PONG`, µs, 10 passes of 2,000 | 77.8 (56.7–103.7) | 82.5 (50.5–107.8) | 80.5 (60.2–103.9) | 80.3 (56.7–99.8) |
| `sv`'s pauses of the port's reading, a boot, 444 MB in | 35,127 (24,296–42,643) | 2,336 (1,311–4,470) | 44,801 (36,614–49,458) | 7,044 (6,884–7,307) |

What to take from it. A long record moves about four times as fast into
the guest and about three times as fast out of it. Neither change does
that alone inwards: with one pull a message the gateway is what the
port waits for whatever the sockets hold, and with 8 KiB sockets the Mac
is. Outwards the sockets are the whole gain, since the gateway's sends
did not change. A short record costs its round trip, about 80 µs, as
before: a record of 4,000 bytes is 48 MB/s on either build.

## Where the time went

A scratch `sv` that counts in sv/port.c (reads and writes, their time by
`sv`'s clock, and how many messages each wake of the port's reader
queued), kept out of the tree; one boot a row, 402.7 MB in and 401.1 MB
out, timings from quiet boots.

- **A read is half a message.** The console driver's buffer is a page,
  4,096 bytes, and `sv` reads `SYS_MSG_MAX`, 4,000: 197,382 reads for
  402.7 MB, 98,304 of them 4,000 bytes and the rest the 96 bytes left
  in the buffer. So a message is 2,040 bytes on average and the port
  takes twice the messages its bytes need.
- **`sv`'s own work is small.** A read is 0.33 to 0.53 µs and the push
  into the endpoint's queue 0.18 to 0.26 µs, about 1.4 µs per 4,096
  bytes; a write is 0.61 to 1.05 µs per 4,000 bytes, and none of
  104,549 was refused, so the port's output ring never held bytes.
- **A supervisor call** is 1.15 to 1.2 µs (`tests/hello`, below). On
  `main` the gateway made one for each message in, about 2.3 µs per
  4,000 bytes, and still makes one for each message out.
- **The Mac moved 8 KiB a wake.** With the new gateway behind 8 KiB
  sockets the port's reader woke 45,752 to 48,423 times for 402.7 MB,
  once for each of the 49,152 pieces of 8 KiB the pair passed, and
  queued four messages in most. A record of 1 MiB crossed the client's
  socket in 128 pieces and the pair in 128 more, each a wake of the
  thread that reads it. This is most of `main`'s 10 to 15 µs per 4,000
  bytes; the copies (five of each byte inwards: the kernel's to `sv`,
  the queue, the completion queue, the gateway's message, the record)
  were not timed apart.
- **With the new gateway and a pair that holds 64 KiB or 1 MiB** (the
  client's sockets still 8 KiB) the reader woke 13,179 to 13,493 times
  and filled the queue, 16 messages, in 11,860 to 12,171 of them: `sv` is
  ahead of the gateway again, about 31 KiB a turn, and each turn is a
  hand-over between `sv`'s main thread, which reads the port, and the
  gateway's.

## What was tried and not built

Two changes to sv/port.c, as scratch builds under the new gateway and
sockets, nine passes in three boots each, in the same sitting, where
this change's own build read 961 MB/s in (921–1,351) and 1,131 out:

| `sv` | In, MB/s | Out, MB/s |
|---|---|---|
| A message filled to `SYS_MSG_MAX` from as many reads as it takes | 1,124 (1,091–1,175) | 1,046 (563–1,106) |
| A paused port read on the doorbell of the cell that made room, not on the main thread's next wake | 1,358 (1,339–1,385) | 1,060 (1,036–1,093) |
| Both | 1,579 (1,527–1,879) | 1,086 (1,023–1,127) |

They change what every port's holder sees (fewer, fuller messages) and
which thread reads a port, so they are a change of their own. Sends were
not batched: the runtime has no call that pushes several `MSG_SEND`s and
reads their results, and the gateway must see a refused one. A doorbell
is about a third of the 3.5 µs a message out costs now.

## Whole commands

`garden blob put` and `garden blob read` of fresh random blobs of 1 MiB
and 8 MiB, the rate by the difference, on an instance with the gateway,
the source cell and the filesystem (`gateway=0 source=1 fs=2`), each
build's own `garden`. Three boots a build, turn about, five blobs of
each size a boot; the boots' medians, with the least and the most of all
fifteen.

| Command | `main` | This change |
|---|---|---|
| `garden blob put`, MB/s | 134, 133, 137 (121–143) | 199, 198, 199 (174–240) |
| `garden blob read`, MB/s | 303, 226, 286 (221–350) | 295, 301, 346 (239–435) |

A put is half again as fast, which is what the port's numbers say for a
command whose other work stays: 1/134 less 1/274 plus 1/1,072 is 1/211.
By the same sum a port that cost nothing would give about 260 MB/s: the
rest of a put is its copies and its SHA-256 passes. A read does not show
the port's gain.

## `tests/hello`

Three boots a build, turn about, each kit's own initramfs. Neither
change is in `sv` or the runtime.

| Measure | `main` | This change |
|---|---|---|
| sync, ns per round trip | 1,180 / 1,175 / 1,152 | 1,179 / 1,149 / 1,126 |
| batched, ns per op | 5 / 5 / 5 | 5 / 5 / 5 |

## Not measured

The browser host, whose ports are vsock streams (the pulls apply there,
the Mac's sockets do not), and the Raspberry Pi. A put of more than
8 MiB: the source cell, which this change does not touch, refuses one
of 16 MiB.
