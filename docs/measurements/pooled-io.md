# 2026-12-14, pooled mailbox records, charges, residency and message cost

Garden `dc6ef519` with and without a Bedrock prototype of the proposal in
[`827e147f`](https://github.com/playbit/garden/blob/827e147f/docs/mailbox.md#pooled-io-storage)
on an Apple M5 Max running macOS 27.2 with 16 KiB pages.
Each headless incognito VM ran Garden Linux 7.3.3 with 4 KiB pages,
four vCPUs, 2,048 MiB and EL0 cells without nesting. The counter ran at
24 MHz. [Reservation and release](../mailbox.md#pooled-records-and-progress)
apply to Bedrock Channels regardless of how the compiler places a G Channel.

## Storage inventory

| Path | Capacity and pressure | Owner and lifetime |
|---|---|---|
| [Submission and completion](../../cell/sys.h) | 64 KiB each per cell. 1,019 submission slots, 16 completion pages. A full CQ delays delivery. | Cell RAM. Submitted IPAs are valid for the call. A CQ entry belongs to the reader until it advances the tail. |
| [Channel FIFO](../../bedrock/cap.h) | Previously 16 × 4,312 bytes plus 24 bytes in **each** direction, written at creation. Occupancy 0–16 includes buffered and pending messages. | Creator's share until both endpoints go, even across transfer or exit. Previously the pages stayed at the object index for reuse until pressure. |
| [Send and receive](../../bedrock/mailbox.c) | Up to 4,000 bytes and eight moves or loans per record. Pending sends and ROOM obligations share 128 slots per sender. Pull credits and ROOM links live in capability tables. | Bedrock owns copied bytes until take or discard. Space capability charges travel separately. Completion notes keep the sender's obligation until posted. The 32 loan claims per lender can outlive the record. |
| [Boot and spawn](../../bedrock/main.c) | Init grants, program requests and EXITED use FIFO positions. An exit owed to a full queue holds its ended slot. A function child's first message goes straight to its fresh CQ. | Machine room for Bedrock Channels, creator shares for cell-created Channels. The pager binder sponsors its reply pair. No dependency on startup code in G. |
| [Stream ports](../../bedrock/port.c) | 4,000-byte input scratch each, then up to 16 messages including EOF. Pause reads on full. Output rings hold 4 MiB each for agent, peer, GPU and build, 4 KiB for vault. | Bedrock owns the rings and scratch. Input follows the receiving capability. A partial write leaves bytes until flush or disconnect. ROOM follows drain or close. |
| [UDP](../../bedrock/udp.c) and [clipboard](../../bedrock/clipboard.c) | UDP input and replies use FIFO records. Socket writes finish in the call. Clipboard has 16 sessions, a 4,000-byte frame and a 64,000-byte output ring. Deferred writes consume sender slots and device FIFO records. | Bedrock holds device buffers. A clipboard opener pays for both directions. Refill selects the oldest deferred frame across sessions. Disconnect completes or discards outstanding work. |
| [Other events and output](../../bedrock/cell.h) | Per cell, 256 input events plus the latest move, 4,352 bytes of console staging, a partial line and 32 log chunks. Revision, commit, loan and exit notices use existing state. | Cell state or capability slots. Console bytes survive the lock release, logs until slot reset. These guarantees remain independent of message pressure. |
| Memory, Space, GPU and calls returning directly | Mappings, pending blocks and the GPU wire have their own accounting. CLOCK, NOP and synchronous result copies retain no mailbox bytes. | Object, store or device lifetimes. No new message record. |

## Charges and occupancy

[tests/io_pool.c](../../tests/io_pool.c) creates 256 one-way depth-eight
Channels. The cell cancels credit on every reader so the CQ cannot hide
queue occupancy. Each phase fills all selected FIFOs before draining any.
The first instrumented boot per variant sampled at six CLOCK calls
under the Bedrock lock. Sum FIFO counts and the share's object and queue
charges. Count resident bytes as mapped page spans less `room_absent`
using guest pagemap, for the old queues or the pooled headers, payloads
and bitmap. The eight-slot variant also counts the page of its cache
used by this sender. These are resident storage pages, excluding common
object and capability tables, page tables, cell RAM and unrelated VM
memory. Consecutive samples include pages retained for reuse.

| Queued at sample | Old arrays, KiB | Pool only, KiB | Eight slots, KiB | Inline 16, KiB |
|---|---:|---:|---:|---:|
| Idle | 34,816 | 0 | 0 | 0 |
| One 16-byte record | 34,816 | 12 | 12 | 8 |
| Two full depth-eight buffers, 16 bytes | 34,816 | 72 | 48 | 12 |
| One per Channel, 16 bytes | 34,816 | 1,084 | 1,060 | 88 |
| Eight per Channel, 16 bytes | 34,816 | 8,644 | 8,620 | 676 |
| Eight per Channel, 4,000 bytes | 34,816 | 8,644 | 8,648 | 8,676 |

At all six samples the share paid 35,877,376 bytes for the old pairs,
17,921,024 for the plain or eight-slot pool and 17,986,560 for inline.
Each pair includes two 441-byte object charges in these builds.
The inline pool charges 16 × (336 + 4,000) + 2 bitmap bytes per usable
direction. A one-way pair costs 70,260 bytes and a duplex pair 139,638
versus 140,146 before. The machine rounds each of the three combined
regions to pages. It reserves enough for all positions to hold maximum
messages, even while empty. A drop frees the charge. A drain frees
indices and can leave pages resident. These samples follow a rising
high-water mark. They do not predict residency in a sparse workload
after a large burst. A slow reader can keep a shared page resident
even after the other records on that page have been freed.

The plain pool uses 320-byte headers and a 4,000-byte row per index.
For the cache trial each sender slot had eight reusable 16-byte buffers
and a busy mask in Bedrock static storage (129 bytes per possible sender,
about 16 MiB of extra machine promise). Take the lowest free bit on a
short send, clear it on record release and use the normal row on a miss.
The observed mask was 1 with one short record, 255 at each short burst
and zero with maximum messages. Only eight of 2,048 simultaneous short
messages fit. Keeping 16 bytes in every occupied header instead costs
32 KiB of additional resident headers at that peak and avoids touching
the large rows for all 2,048. The benefit concerns pages touched.
These measurements do not establish a CPU cache speedup.

### Saturating buffers and pending sends

A second instrumented run added two saturation phases and a final
depth-16 run to the same test. With 256 depth-eight Channels the first
16 FIFOs each hold eight buffered and eight pending messages. All 128
pending slots are now occupied. Fill the remaining 240 buffers with
NOW sends before reading any. Check refusal at a full FIFO and at a
queue with physical room but no sender slot left. Drain in order, checking
every TAKEN sequence against its promoted message. Finally reopen all
256 Channels at depth 16 and fill all 4,096 positions with 4,000 bytes.

| Occupied positions | Arrays, KiB | Plain, KiB | Eight slots, KiB | Inline 16, KiB |
|---|---:|---:|---:|---:|
| 2,176 × 16 bytes | 34,816 | 9,192 | 9,168 | 720 |
| 2,176 × 4,000 bytes | 34,816 | 9,192 | 9,196 | 9,224 |
| 4,096 × 4,000 bytes | 34,816 | 17,284 | 17,288 | 17,348 |

Charges stayed the same at both depths. The intervening 2,048 large
records now touch 8,720 KiB with inline storage, including 44 KiB of
headers retained from the new short burst. The six-sample series above
preceded that change. The inline choice adds 65,536 charged bytes over
the plain pool for 256 Channels. At saturation the eight-slot cache saves
24 KiB over plain for short messages and adds 4 KiB for large ones.
Inline saves 8,472 KiB for short messages and adds 32 KiB for large ones
at the same 2,176 positions.

## Timing

Run `./run.sh incognito=1 _build/tests/io_pool.bin` after `gmake`.
The same guest test, kernel and Mac runner ran against each Bedrock
binary, substituting only `/init` in the initramfs. Timed boots had no
residency probes. Creation includes setting each reader to counted mode.
Reopen repeats after dropping the 256 pairs. The warm loops use one
Channel while 255 sit idle. Each loop sends and checks 32,768 values,
one send call per value and one receive call per batch. Times cover
both sides including CQ reads, in a single cell. They exclude the
CLOCK sampling phases. Each number below is the median of boot means
in ns per pair or per delivered value. Parentheses give the range.

Four boots each in orders ACDB, CBAD, BDCA, DABC, with A the old
arrays, B the eight-slot trial, C the plain pool and D the inline pool.

| Operation | Arrays | Plain | Eight slots | Inline 16 |
|---|---:|---:|---:|---:|
| First creation | 21,290 (19,705–42,774) | 4,305 (3,941–4,685) | 4,148 (3,891–4,762) | 4,528 (3,837–6,618) |
| Reopen | 3,276 (3,165–6,544) | 3,968 (3,912–4,163) | 4,347 (3,688–7,922) | 4,170 (3,778–5,358) |
| 16 bytes, single | 5,461 (5,165–9,448) | 5,343 (5,318–5,535) | 5,619 (5,189–7,305) | 5,824 (5,177–7,785) |
| 16 bytes, eight | 3,374 (2,904–4,224) | 3,072 (2,959–3,190) | 3,235 (2,886–3,959) | 3,475 (2,967–4,643) |
| 4,000 bytes, single | 6,848 (5,263–13,536) | 5,491 (5,378–5,645) | 5,851 (5,336–7,644) | 6,681 (5,411–10,090) |
| 4,000 bytes, eight | 3,378 (3,076–6,347) | 3,158 (3,042–3,308) | 3,696 (2,968–4,533) | 4,727 (3,231–5,629) |

The large burst result prompted a direct repeat on the same shared
machine, eight boots each in ABBA BAAB order twice. With arrays and
inline respectively, 16-byte bursts took 3,199 (3,093–3,382) and
3,260 (3,161–3,438) ns per value. Full bursts took 3,472 (3,257–3,578)
and 3,549 (3,484–3,799) ns. The initial 40% difference did not repeat.

### Ports

The arrays and inline builds above ran the G gateway with `agent=1 incognito=1 gateway=0`,
two boots each in ABBA order, three samples per boot. Run
`python3 tests/portbench.py _build/garden.sock in 1048576 64 3` then
`python3 tests/portbench.py _build/garden.sock ping 1000 3`.
The six-sample median input rates were 300.5 (155.4–932.1) and
299.6 (264.2–914.8) MB/s. Ping took 69.6 (66.7–340.7) and
207.0 (69.5–427.8) µs per round trip. The port paused and resumed
in the separate stalled-reader test. The considerable variation within
each build leaves the effect on port latency unresolved.

### Direct comparison

After separating send acceptance from the pending record pointer for
conditional pulls, we repeated the eight-boot direct comparison. The first
four boots of each kind also had separate hello and ping boots in the
same order. All timed boots completed. Rates are medians of per-boot
rates, rounded to thousands of values or pairs per second.

| Operation | Arrays, ns | Inline 16, ns | Arrays, thousands/s | Inline 16, thousands/s |
|---|---:|---:|---:|---:|
| First creation | 24,622 (21,348–31,180) | 5,515 (4,276–7,174) | 41 | 181 |
| Reopen | 3,501 (3,223–3,754) | 4,448 (4,081–5,527) | 286 | 225 |
| 16 bytes, single | 6,317 (5,845–6,759) | 6,070 (5,615–6,772) | 158 | 165 |
| 16 bytes, eight | 3,560 (3,223–4,078) | 3,442 (3,161–3,792) | 281 | 291 |
| 4,000 bytes, single | 6,369 (6,228–6,566) | 6,676 (6,216–7,239) | 157 | 150 |
| 4,000 bytes, eight | 3,647 (3,536–4,182) | 3,706 (3,587–4,106) | 274 | 270 |

| Control, ns | Arrays | Inline 16 |
|---|---:|---:|
| C hello, synchronous NOP | 1,463.5 (1,363–1,494) | 1,463 (1,423–1,534) |
| C hello, batched NOP | 9 (7–16) | 7.5 (7–8) |
| C ping/pong, standing round trip | 42,665 (16,851–171,127) | 38,690 (30,385–62,518) |
| C ping/pong, batched round trip | 3,054 (2,920–3,220) | 3,204 (2,899–3,376) |
| C ping/pong, counted round trip | 26,344 (18,267–56,394) | 56,804 (24,141–142,045) |

Use `_build/tests/hello.bin` or `_build/tests/ping.bin _build/tests/pong.bin`
in place of the pool test. Hello times one million of each operation,
ping 1,000 of each round trip. Counted ping varied widely. An earlier
four-boot series had medians of 32,760 ns for arrays and 23,012 for inline.
Repeat on an idle host before drawing conclusions about handoff latency.

### Saturated delivery

After rebasing on `d1d826b8`, the Bedrock binary matched the inline
binary from the direct comparison byte for byte. Repeat the four-way
boot order above with the extended test. One untimed saturation pass
per size samples occupancy. Then time 16 passes of 2,176 values including
the two refusals, receipt and sequence checks in each pass. The one-queue
loops follow. All 16 timed boots completed. Medians of four means and
ranges in ns per value follow. Compare columns within this series, since
absolute timings changed substantially between sittings.

| Operation | Arrays | Plain | Eight slots | Inline 16 |
|---|---:|---:|---:|---:|
| 16 bytes, single | 4,838.5 (4,717–5,296) | 4,792.5 (4,701–4,954) | 4,773 (4,729–4,819) | 4,771.5 (4,701–4,842) |
| 16 bytes, eight | 2,699.5 (2,668–3,001) | 2,661.5 (2,654–2,824) | 2,687 (2,670–2,704) | 2,683 (2,665–2,698) |
| 16 bytes, saturated | 2,789.5 (2,687–3,131) | 2,783 (2,659–2,823) | 2,782 (2,677–2,839) | 2,779.5 (2,641–2,917) |
| 4,000 bytes, single | 4,871.5 (4,832–5,316) | 4,842 (4,785–4,872) | 4,855.5 (4,825–4,989) | 4,885.5 (4,795–5,199) |
| 4,000 bytes, eight | 2,831 (2,779–2,963) | 2,798.5 (2,742–2,843) | 2,806.5 (2,790–2,910) | 2,834.5 (2,784–2,884) |
| 4,000 bytes, saturated | 3,176 (3,025–3,425) | 2,962.5 (2,939–3,078) | 2,962 (2,905–2,986) | 2,991 (2,886–3,122) |

Median saturated rates in the same order were 358,497, 359,341,
359,456 and 360,087 values/s for 16 bytes and 314,985, 337,562,
337,615 and 334,462 values/s for 4,000 bytes. The short-message
ranges overlap. The case for inline storage rests on residency.

## Sizing decision

Keep automatic reservation by usable direction and 16 inline bytes.
This removes the idle payload cost. First creation avoids writing both
queues. Reopening loses the old shortcut that reused already backed queues
without another machine room check. Warm bursts differed by a few percent
in the direct comparisons. Maximum messages still copy into Bedrock and
back out. Nothing here supports exposing a G tuning knob or splitting
duplex endpoints.

### Can pending storage follow the sender?

Withdrawal alone does not lower the peak. Every sender can leave every
offer live until a reader arrives. A smaller promise is possible if
ordinary offers have a hard aggregate limit, remain charged to their
sender until promotion or take, and are withdrawn before its credit
is reused on exit. For ordinary traffic alone, sum the declared depths
and add the smaller of the combined pending tails and 128 positions per
admitted sender. Charge each sender allowance once across all its queues.
The 128 is an upper bound because outstanding notes and ROOM waits share it.

| Model for 256 one-way Channels at depth eight | Records | Bytes including 512 objects |
|---|---:|---:|
| Declared buffers only | 2,048 | 9,106,176 |
| Buffers plus one sender's 128 | 2,176 | 9,661,200 |
| Buffers plus 16 senders' 128 each, or the present guarantee | 4,096 | 17,986,560 |

These are calculated charges. The one-sender estimate saves 8,325,360
bytes of promise. For the same occupied records it saves no resident
payload pages. A separate 128-record allowance alone costs 555,024
bytes per sender. Reserving it unconditionally could cost more than
the current tail for a sender with few queues.

A split needs admission before a new sender can use its rights, including
after transfer. Promotion hands the existing record to the buffer charge
under the lock. A rendezvous returns the sender's storage directly.
A still-owed completion continues to consume a pending slot. A tentative
NOW offer may need temporary room even when all pending allowances are
busy. Nobody can depend on another reader draining to provide it.

Explicit asynchronous posts, deferred device writes and offers allowed
to outlive a sender need guaranteed independent backing. Sixteen
successive senders can each leave 128 pending behind the same 2,048
buffered records, even if just one sender runs at a time. Recycling
a sender allowance on exit would spend that promise twice. Reserving
all 16 positions per usable direction still covers these legal sequences
and needs no migration on promotion, cancellation or exit. Keep that
guarantee pending a separate admission and lifetime policy.
