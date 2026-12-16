# 2026-12-15, two Macs, peer port and link copy costs

[Machines step 7](../machines_plan.md#25-paths). On the two physical
Mac minis, bypassing both host bridges and helpers improved the raw
peer port median. With the full link, it removed nearly all the measured
host process CPU but gave no clear throughput win. **Bedrock consumed
the most measured CPU on the link path.** The replay change removes
about five payloads of guest copying per record. It leaves the number
of doorbells essentially unchanged.

## Where the time goes

Same [machines, cable, workload and accounting](direct-costs.md) as
#336. Only the two guest paths here, both with four credits or test
replies outstanding. The raw path verifies the payload then replies.
The link returns credit on successful sink delivery and the app sends a
final count after verification. No AP, account or guest NIC. SSH handled
setup and consoles separately. All application traffic used TCP_NODELAY
over the dedicated Thunderbolt Bridge. The test used synthetic plaintext.

Four fresh pairs per row. Each times 100 sequential eight-byte echoes
followed by four blocks of 2,048 checked records, rotating the starting
size among 3,950, 3,952, 3,953 and 4,000 bytes. Each ends with a 500 ms
pause and a final echo. See #336 for long idle measurements. Below are
medians (ranges) of the 4,000-byte blocks and the per-boot mean echo
times. Keep the slow boots in the range.

| CPU per record, µs | Peer only | With link |
| --- | ---: | ---: |
| Python helper | 45.0 (44.6–192.4) | 73.0 (72.3–88.0) |
| Mac runner | 19.8 (19.5–55.8) | 34.0 (33.4–40.3) |
| Bedrock | 22.0 (19.5–73.2) | 170.9 (170.9–190.4) |
| App and framing | 26.9 (19.5–63.5) | 36.6 (34.2–39.1) |
| Link cell | — | 51.3 (39.1–53.7) |

These are CPU times per verified record, **summed across both ends**,
with the regular Mac runner and Python helper. Do not read them as
fractions of elapsed time. Work overlaps. Host time covers the helper
and runner processes, excluding separately accounted virtualization
work. Guest process ticks have 10 ms resolution per block endpoint.
Bedrock includes serving the cells and ports. Adding the link changes
the work Bedrock does, so timing just the link cell misses much of the
cost. The peer-only app has no framing worker.

## Remove host stages

```mermaid
flowchart LR
  A[Guest port] <-->|virtio console| V[VZ attachment]
  V <-->|pipes| R[Runner bridge]
  R <-->|Unix socket| P[Python or C pump]
  P <-->|TCP| M[Other Mac]
  V <-->|inherited pipes| C[C pump]
  C <-->|TCP| M
  V <-->|connected TCP socket| M
```

- **Bridge** uses [PortBridge](../../host/macos/main.swift) and either
  the Python select loop or a C poll loop in the same helper process.
  Both use one buffer of up to 64 KiB and finish each write before
  reading the next chunk. The C loop returns to Python for console
  markers. The change includes socket wait behavior as well as language.
- **Pipes** attaches two inherited pipes to the virtual console and gives
  the C helper the other ends, skipping the bridge and Unix socket.
- **Socket** hands the preconnected TCP descriptors to the virtual
  console. Each host sends the other guest's startup bytes before boot.
  The guest waits 300 ms in place of the normal helper delay. No pump
  handles data. Neither inherited arrangement implements late connection
  or replacement of a disconnected peer. Both are private controls.

| Arrangement | Peer MiB/s | Link MiB/s | Peer RTT, µs | Link RTT, µs |
| --- | ---: | ---: | ---: | ---: |
| Bridge + Python | 56.9 (17.2–60.3) | 31.3 (26.2–32.5) | 851 (716–1027) | 1539 (1459–1656) |
| Bridge + C | 58.1 (34.3–59.6) | 13.7 (2.7–33.0) | 814 (685–879) | 1300 (1258–1538) |
| Pipes + C | 63.3 (30.6–63.6) | 24.0 (15.3–32.8) | 779 (711–845) | 1231 (1024–1371) |
| Socket | 71.2 (63.7–74.9) | 30.1 (11.1–35.0) | 510 (477–568) | 1350 (1130–1412) |

On the raw path the helper used 45 µs in Python and 33 µs in C per
record. The direct socket cut median raw echo time by 341 µs. On the
full path the helper and runner together fell from about 107 µs to less
than 1 µs of measured CPU per record. Work done inside VZ need not
appear in those processes. One C bridge run took 2.87 seconds for the
4,000-byte block and averaged 5.39 ms per delivery credit. Its cause
is unresolved. The rates vary too much to rank the pumps for the link.

## Remove guest copies

A separate series alternated four variants on the ordinary bridge
with the C pump. The control is the pre-change link. **Separate app**
moves the framing coroutines beside the link in the port-owning cell
and runs the application in its own cell with only Channel arguments.
**Both** combines this layout with the replay change. The wire, credit
window, lease and record ordering were unchanged.

| Layout | MiB/s | Doorbells | Copy ratio | Guest CPU, µs | Bedrock CPU, µs |
| --- | ---: | ---: | ---: | ---: | ---: |
| Control | 30.3 (27.1–30.7) | 47.4 (47.2–47.5) | 47.9 | 258.8 (249.0–283.2) | 173.3 (161.1–190.4) |
| Replay change | 28.7 (12.6–31.0) | 47.3 (47.1–47.3) | 42.9 (42.9–43.0) | 275.9 (253.9–307.6) | 183.1 (166.0–205.1) |
| Separate app | 33.7 (29.0–34.2) | 46.8 (46.7–46.8) | 47.9 | 219.7 (210.0–239.3) | 134.3 (127.0–141.6) |
| Both | 32.9 (28.3–33.9) | 46.7 (46.6–47.0) | 42.9 | 217.3 (195.3–244.1) | 134.3 (122.1–151.4) |

The copy ratio is the sum of guest `memcpy` byte counts for calls of
at least 1,024 bytes divided by useful bytes. It excludes inlined
copies, byte loops, short fragments and Mac copies. Credit is timed
from retaining each record until processing its Taken. The two columns
for each quantity use the control and replay change in the original
layout.

| Useful bytes | Copy ratio before | After | Credit before, µs | After, µs |
| --- | ---: | ---: | ---: | ---: |
| 3950 | 47.9 (47.8–47.9) | 43.0 (42.6–43.3) | 367 (358–500) | 375 (363–572) |
| 3952 | 47.8 (47.7–47.9) | 42.9 (42.7–43.6) | 382 (375–441) | 445 (379–943) |
| 3953 | 47.9 | 42.9 | 420 (407–496) | 449 (416–561) |
| 4000 | 47.9 | 42.9 (42.9–43.0) | 421 (412–475) | 453 (413–1133) |

In a separate diagnostic, recording call sites of large copies with
the compiler's line tables showed repeated materialization of slice
bodies, task results and frame values. In the control the link cells
copied about 28 payloads, the app cells nine and Bedrock eleven per
record. After the change the link cells copied about 23.

- Reset both replay buffer lengths, the Tail cursor and the retry time
  in place. This avoids copying a fresh 4,168-byte record into the slot.
- Remember whether the retained record is terminal before splitting.
  The flag fits existing padding. On Taken, use it in the oldest slot
  instead of decoding the stored frame again. Finish and Stop retire
  the lane. Data, including Prefix plus Tail, gives back credit.
- Take the incoming array directly into the frame used for decoding.
  Avoid a second assignment through a temporary array.

In the separate-app layout Bedrock used less CPU even though the copy
ratio barely changed. About six payloads of copying moved from the app
cell to the port-owning cell. Moving the adapter alone keeps both local
frame queues. This is a useful next place to measure which operations
park and wake the two cells. No runner, port, Mailbox or placement change
is part of the replay change.

## Check without counters

We repeated the original layout with the regular runner, Python pump
and uninstrumented images, alternating before and after on the two Macs.
Each version got four fresh pairs with the same size rotation.
For each pair we divided all four blocks' useful bytes by their combined
transfer time. The table reports medians and ranges across pairs.

| Measure | Before | After |
| --- | ---: | ---: |
| Combined MiB/s | 29.40 (29.08–30.07) | 29.49 (29.01–30.12) |
| 4,000-byte MiB/s | 29.71 (24.97–30.18) | 30.06 (25.15–30.33) |
| Mean echo RTT, µs | 1829 (1707–1996) | 1838 (1709–1906) |

The replay change reduced copying. We could not establish a speedup.
In the instrumented series the median throughput even fell and credit
turnaround rose. The ranges overlapped in both series.
