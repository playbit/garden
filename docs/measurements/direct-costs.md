# 2026-12-15, two Mac minis, direct Channel costs

[Machines step 7](../machines_plan.md#25-paths) calls for independent
paths between instances. Where does the [direct cable experiment](direct-link.md)
spend its time? On a 4,000-byte workload, native TCP with four outstanding
records gave 150 MiB/s. Crossing both guest peer ports gave 46 MiB/s.
The complete link gave 29 MiB/s and used about 47 doorbells per record
across both guests. Keep four credits and the default socket buffers for
now. The largest throughput drop was already present at the peer ports.
That step includes the Python helpers, port I/O, guest scheduling and
G verification. The largest rise in guest CPU came when adding the two
link cells. The [native controls](#how-fast-can-the-two-macs-communicate)
separate streaming throughput from this small-window workload.

All measurements here crossed **two physical M4 Pro Mac minis**. We used
the same [hardware, guests and dedicated Thunderbolt Bridge](direct-link.md#results)
as #330 with MTU 1,500. Guests had no NIC, AP, internet or accounts. Both host
addresses were link-local with routes on bridge0. SSH handled setup
and consoles separately. Temporary diagnostics used #330 at `29c0ed9e`.
Only synthetic plaintext crossed the trusted cable.

## Compare the stages

Each row includes more of the guest path. The last replaces the test
replies with the link's own delivery credit. In the diagram, a 3,952-byte
message is the example. Each guest runs its app and adapter in one cell.

```mermaid
flowchart LR
  A[Ping] -->|3952 bytes| L[Link cell]
  L -->|4000 byte Data| T[Adapter]
  T -->|2 then 4000| P[Peer port]
  P --> H[Mac 1 helper]
  H -->|TCP| J[Mac 2 helper]
  J --> Q[Peer port]
  Q --> U[Adapter]
  U -->|4000 byte Data| R[Link cell]
  R -->|3952 bytes| B[Pong]
  R -. Taken after delivery via reverse path .-> L
```

- **Native** uses a C process per host with TCP_NODELAY.
- **Peer** uses two G apps, two guest peer ports and two Python helpers
  copying between Unix and TCP sockets. A fixed-size reader assembles
  records across port reads.
- **Framed** adds the [adapter](../../src/tests/direct_link.g) with two
  coroutines, depth-four Channels and a two-byte length. It frames the
  payload itself. The test permits eight-byte replies in this stage.
- **Link** adds the ordinary [records path](../../src/sys/link.g) on
  both ends, with the same framed adapter, offer, lease, replay state
  and four outstanding records. In this stage only the final count
  returns as an application reply during bulk.

Four fresh pairs per path. Start with 100 sequential eight-byte echoes.
Time four blocks of 2,048 records each. Rotate the starting size by one
each run, cycling in table order. Pong checks the sequence and every
payload byte. The first three paths return an eight-byte sequence after
each check and Ping refills one slot per reply. Link instead returns
`Taken` when the sink send completes, which can precede application
verification. All timers run at Ping through receipt of the checked final
count. Each pair then pauses six seconds. The guest cases check a final
echo and both app exits. Rates are useful MiB/s, median (range). Each
size runs first once. The first block often ran slower. The controls
differ in scheduling, verification code and the point of acknowledgement,
so subtracting rows cannot isolate a single component.

| Path | Mean RTT, ms | 3,950 B | 3,952 B | 3,953 B | 4,000 B |
| --- | ---: | ---: | ---: | ---: | ---: |
| Native | 0.38 (0.20–0.48) | 164.7 (83.0–179.4) | 145.3 (63.3–183.0) | 142.1 (93.7–174.3) | 150.0 (102.1–151.3) |
| Peer | 0.93 (0.70–0.99) | 41.0 (27.2–58.7) | 40.3 (22.9–59.6) | 48.0 (21.6–57.6) | 46.2 (23.6–55.9) |
| Framed | 1.06 (0.95–1.18) | 50.1 (24.3–51.3) | 48.5 (24.8–53.0) | 49.3 (27.9–51.2) | 49.1 (30.8–52.2) |
| Link | 1.70 (1.61–1.79) | 32.6 (25.2–35.8) | 31.7 (27.4–34.5) | 29.2 (25.3–31.3) | 29.0 (26.9–30.2) |

The [original fixture](direct-link.md#results) measured 18.786 MiB/s
and 2.170 ms. It waits nine seconds before role assignment and times
512 records of one size. Here the helpers wait 300 ms and three of four
sizes follow another bulk block. No optimization separates these results.

## Two different framing boundaries

A byte array adds eight bytes for the count. A link frame adds 40.
Above 3,952 useful bytes the link retains one credit but emits a Prefix
with 64 body bytes and a Tail with the rest. Each frame gets a two-byte
adapter length. If length plus frame exceeds 4,000 the adapter sends
the length separately. Counts below exclude reverse traffic and retries.
The sends are guest port submissions. TCP can merge or split them.

| Useful B | Link frames, B | Port sends, B | Doorbells per record | Credit, µs | Full, % |
| --- | ---: | ---: | ---: | ---: | ---: |
| 3,950 | 3,998 | 4,000 | 37.1 (37.0–37.3) | 399 (361–528) | 50.2 (47.9–57.3) |
| 3,952 | 4,000 | 2 + 4,000 | 39.1 (38.9–39.2) | 412 (372–474) | 49.5 (45.8–51.2) |
| 3,953 | 104 + 3,937 | 106 + 3,939 | 47.4 (47.3–47.5) | 443 (413–509) | 46.9 (45.4–49.4) |
| 4,000 | 104 + 3,984 | 106 + 3,986 | 47.4 (47.3–47.4) | 454 (431–492) | 49.5 (45.6–50.7) |

In all 16 Link blocks, Ping's helper sent exactly the forward byte
total above times 2,048 plus one 42-byte control frame. The size
transitions show up on the actual path as well as in the encoder.

For the sending lane, timestamp each retained payload with the Arm
counter. Stop at processing of the corresponding Taken, including every
sequence covered by a cumulative reply. Divide the sum by 2,048 for
mean turnaround. Accumulate intervals from taking the last free slot
until a slot frees, divided by first retention through last credit.
At 4,000 bytes the lane averaged **3.46 of four** occupied. Only about
half the time had all four occupied. The extra frame at 3,953 costs
more doorbells than the extra port send at 3,952.

## CPU, copies and idle work

Per 4,000-byte record, summed across both machines. Host and guest are
separate accounting views. Do not add them. The last column divides
large guest `memcpy` bytes by useful bytes.

| Path | Host CPU, µs | Guest CPU, µs | Doorbells | Copy ratio |
| --- | ---: | ---: | ---: | ---: |
| Native | 8.6 (8.5–26.7) | — | — | — |
| Peer | 76.5 (64.3–191.6) | 70.8 (48.8–102.5) | 4.1 (4.0–4.1) | 9.0 |
| Framed | 63.2 (60.3–109.3) | 61.0 (58.6–78.1) | 8.4 (8.3–8.7) | 16.0 |
| Link | 111.8 (106.3–124.9) | 263.7 (249.0–293.0) | 47.4 (47.3–47.4) | 47.9 |

- Native uses process CPU clocks. Guest runs sample the two Python
  helpers' process clocks and both runners' user and system ticks
  (`PROC_PIDTASKINFO`, 125/3 ns per tick) on reading console markers.
  This excludes separately charged virtualization work.
- In Linux, read fields 14 and 15 of `/proc/PID/stat` for Bedrock and
  each test cell at block markers. A tick is 10 ms. The process CPU
  clocks gave no usable readings in the pilot. Guest CPU on Link was
  about 176 µs in Bedrock, 54 µs in the link cells and 34 µs in the app
  cells per record. Count `VM_EXIT_DOORBELL` returns for the test cells.
- Temporary linker wrappers count `memcpy` calls of at least 1,024 bytes
  by requested byte length. On Link, roughly 9 payloads passed through
  app cells, 28 through link cells and 11 through Bedrock per payload
  delivered. This excludes short fragments, loops such as pushes into
  replay storage, inlined copies and Mac copies. App and Bedrock use
  block markers. Link samples span first to last retention and credit
  at Ping and first to last assembled body at Pong. Treat these as
  estimates. The counters and console markers themselves add work.

Over the six-second pause the totals below include the marker overhead.
Native slept on connected sockets with no traffic from the apps and
used 0.047 ms of combined CPU (0.032–0.058). Guest
traffic is Ping's TCP payload during its pause. Pong's interval ends
on the post-idle request. The last delivery credit can overlap the
start of the pause.

| Path | Host CPU, ms | Guest CPU, ms | Doorbells | Ping sent / received, B |
| --- | ---: | ---: | ---: | ---: |
| Peer | 2.1 (1.5–2.7) | 0 (0–10) | 6.0 | 0 / 0 |
| Framed | 2.3 (1.3–2.4) | 0 | 10.0 | 0 / 0 |
| Link | 6.6 (4.8–7.2) | 10 | 930.5 (929.0–933.0) | 168 / 126 |

Link checks deadlines even without traffic. The
[100 ms wait](../../src/sys/link.g) and lease replies deserve separate
profiling before changing wakeups. A longer sleep must still respect
retry and expiry deadlines.

## Vary one thing at a time

Another four fresh pairs per variant, alternating within each rotation.
Use the four-credit control in this series for comparison. The table is
for 4,000 useful bytes. Only the private build's link window changes for
two and eight. Local Channels and port queues stay the same. In the
last row the adapter forwards the frame unchanged and derives its length
from the inline or stored slice in the 40-byte header. It bounds the body
at 3,960 bytes and still passes the frame through normal decoding.

One extra no-length attempt stopped before timing. The temporary test
expected a read to end exactly after the first startup byte and could
receive both startup bytes at once. The repeat uses the same binary.
The assertion is specific to the benchmark.

| Variant | MiB/s | Mean credit, µs | Full, % | Doorbells | Copy ratio |
| --- | ---: | ---: | ---: | ---: | ---: |
| Two | 20.3 (7.3–20.7) | 334 (328–923) | 78.3 (78.0–79.0) | 49.3 (48.5–49.4) | 47.9 |
| Four | 30.1 (28.5–32.7) | 439 (394–453) | 45.4 (41.9–51.5) | 47.4 (47.2–47.5) | 47.9 |
| Eight | 33.5 (30.2–33.7) | 777 (769–838) | 5.1 (2.4–8.3) | 45.4 (45.2–45.8) | 47.9 |
| Four, no outer length | 24.3 (15.5–32.2) | 621 (402–899) | 56.9 (42.1–69.3) | 47.5 (47.2–47.5) | 46.9 |

Eight credits gave an 11% higher median rate than four, with overlapping
ranges and 77% longer mean credit turnaround by the medians. We kept
all completed runs, including a slow two-credit pair. At 3,952 bytes
removing the length reduced median doorbells from 39.0 to 37.3 but
rates varied widely, 11.1–35.1 MiB/s versus 29.0–35.2 with the length.
There is no clear speed win from either change.

The compiler reports 4,168 bytes per retained record. Across nine lanes
the arrays reserve 75,024, 150,048 and 300,096 bytes per link cell for
two, four and eight slots respectively. These are static capacities,
excluding the rest of the state, stacks, local queues and instrumentation.
Eight increases capacity by 150,048 bytes per endpoint over four. It
also holds records longer. These trials exercised orderly delivery,
idle renewal and a final echo. They do not qualify a changed window for
replay, stalled consumers, expiry or closure.

At 4,000 bytes omitting the length saved about one payload copy.
At 3,952 it saved one port send. The receiver now depends on G's slice
representation and a visible header. Keep the independent length until the session
format is decided. First test moving the staging blit into the
adapter's single-send branch. A frame that will be sent separately is
already available unchanged.

Next isolate the host helper with an identical native pump, then count
which sends park between app, link and port. Try passing a complete frame
directly when already available, retaining bounded reassembly for partial
reads. Target the extra queue and repeated body copies before enlarging
the replay ring. Keep one retained record per delivery credit and the
existing ordered delivery, retry, lease and close rules. TCP acceptance
cannot release credit. Do not add a second per-record reply to the adapter.

## How fast can the two Macs communicate?

All the controls below used the **two physical minis** above, Ping to
Pong on the same Thunderbolt Bridge. Each number is a median (range)
of three runs. Rates count useful bytes at the receiver or through the
last checked reply. They are achieved application rates, sensitive to
message size and how often the sender waits.

| Native workload | TCP | UDP |
| --- | ---: | ---: |
| iperf3, 128 KiB writes, MiB/s | 7,621 (7,458–7,645) | — |
| iperf3, 4,000-byte writes, MiB/s | 2,053 (1,502–2,366) | — |
| Eight-byte echo, mean RTT in µs | 250 (187–298) | 233 (173–260) |
| One record outstanding, MiB/s | 31.9 (28.1–32.7) | 17.7 (17.4–29.8) |
| Four records outstanding, MiB/s | 156 (150–157) | 130 (128–141) |

For streaming, repeat the [earlier iperf3 test](ap-link-baseline.md#reference-programs)
with both ends bound to their bridge addresses. Use iperf3 3.22.1,
one TCP stream, receiver rate, `-O 1 -t 4 -J` and `-l 131072` or
`-l 4000`. The earlier native QUIC stream reached 85.7 MiB/s with one
final reply. That used quic-go and a different workload.

For the request and reply controls, a temporary C program on each Mac
used blocking sockets bound to the interface and addresses, TCP_NODELAY
or connected UDP. Each pair ran ten warmup echoes, 100 timed echoes, then
512 records of 4,000 bytes at each window size. The receiver checked the
counter and contents and returned a four-byte counter per record. The
sender refilled one slot per reply. UDP split each record into 1,400,
1,400 and 1,200 bytes with no retries. This matches Garden's useful
sizes and window but omits link framing, leases and delivery work.

### How much does buffering buy?

A longer native series used 100 warmups, 10,000 timed echoes and 16,384
records per window, checking a counter in each chunk. Mean RTT fell to
91 µs (90–92) for TCP and 97 µs (95–97) for UDP. Four outstanding records
gave 182 (179–189) and 175 (160–193) MiB/s respectively. Use the short
series above when comparing to the guest workload.

In a separate native series we swept the outstanding record count in ascending
order on each connection, again with 16,384 records per size. We started after
100 four-byte echoes. We varied the default and larger buffers across
three TCP pairs of runs, then ran UDP three times. We sampled the sender with
`getsockopt(SO_NWRITE)` after sending and TCP receiver with
`ioctl(FIONREAD)` before reading every 61st record.

| Outstanding | TCP default, MiB/s | TCP requesting 1 MiB, MiB/s | UDP default, MiB/s |
| ---: | ---: | ---: | ---: |
| 4 | 170 (168–186) | 174 (173–175) | 157 (156–157) |
| 16 | 640 (640–642) | 687 (686–691) | 346 (345–348) |
| 64 | 977 (958–989) | 864 (786–900) | — |
| 256 | 978 (904–993) | 934 (877–1,129) | — |

Both ends reported 131,768 bytes for `SO_SNDBUF` and `SO_RCVBUF` on
new TCP connections, or 1,049,800 after requesting 1 MiB for each before
connect or listen. UDP reported 9,216 and 786,896 respectively.
At four outstanding records the largest sampled TCP send queue was
16,000 bytes with either setting. At 256, median sampled maxima rose
from 163,864 to 1,016,000 bytes with larger buffers. There was little
gain from queuing so much at the sender. These are local snapshots.
Only the receiver can acknowledge delivery and return link credit.

In three more boots of the original TCP fixture, sampling after each
Ping helper send and before each Pong helper read gave peak queued
send bytes of 8,184, 12,170 and 8,184. Peaks at the receiving socket
were 8,078, 8,184 and 8,078 bytes. Both started at 131,768 bytes of
capacity. No evidence here that a larger socket buffer would help
Garden's four-credit path.

### TCP and UDP with the original guest workload

A second series kept both guest binaries and the workload unchanged.
Temporary Python helpers timed frames on both transports. TCP forwarded
the original byte stream. UDP sent each length-prefixed frame in chunks
of at most 1,400 bytes with an eight-byte fragment header and reassembled
one frame at a time. Both helpers used the same bound bridge addresses.
The UDP helper had no retransmission or congestion control. In a pilot,
Ping closed its UDP socket before Pong exited and Pong saw a socket
error after bulk. We restarted the series with Ping holding that socket
open for one second after guest exit, outside the timers.

| Guest measurement | TCP | UDP |
| --- | ---: | ---: |
| Mean echo RTT, µs | 1,917 (1,769–2,166) | 1,886 (1,624–1,897) |
| Of that, between helpers, µs | 487 (443–568) | 476 (404–493) |
| Useful MiB/s | 18.54 (17.28–19.52) | 19.10 (18.73–19.52) |

Both the short C and guest series ran TCP, UDP, UDP, TCP, TCP, UDP.
Ping's helper timed each echo from outgoing request to incoming reply.
Subtract Pong's time from observing the incoming request to observing
the outgoing reply. Each duration uses one Mac's monotonic clock.
This leaves the host sockets, cable and part of the helpers, including
scheduling. Those accounted for 25–26% of the total echo time in these
runs. The remainder includes both peer ports, VM scheduling, link cells
and apps. This split does not attribute bulk transfer time.

The two guest ranges overlap. The measurements give little reason to
switch to datagrams for speed on this cable.
