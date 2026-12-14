# 2026-12-14, Bedrock port output under backpressure

**M6 and K4.** The agent, GPU, build and vault ports each have a 4 KiB
byte ring. The peer has 1,032 KiB. Each empty ring reuses offset zero
on the next enqueue. This saves **15,340 KiB per machine (93.6%)**,
reducing reserved output storage from 16,388 KiB to 1,048 KiB.
These are prototype results on `07a5be15`, including
[#269](https://github.com/playbit/garden/pull/269). No compiler, G API,
Channel or cancellation change is needed.

The simplest uniform alternative is 1,032 KiB on all five ports. It
eliminates the size choice entirely at the cost of another 4,112 KiB
of machine commitment. Giving only the peer a larger ring preserves
the vault's existing bound and saves that commitment without
changing admission or the drain loop. The tradeoff is more immediate
retries on the build pipe, quantified below.

## What the peer needs to hold

[KVTS](../../lib/kvts.c) chains chunks with MORE and NEXT. A tree can
exceed any of these rings. One request can produce an 88-byte ROOT
followed immediately by a LEAVES frame, up to
[1,050,118 bytes](../../lib/kvts.h). The next large chunk needs another
request. The [raw replicator](../../src/sys/replicator.g) waits on each
ordinary send of at most 4,000 bytes. The leader limits its unsolicited
CHANGED traffic to 64 × 56 bytes at the start of a turn. The follower
can still send new hints while awaiting a reply. Both read and write from
the same select loop. ROOM wakes a writer when capacity returns, but two
parked writers cannot drain one another's input.

```mermaid
sequenceDiagram
    participant F as Raw follower
    participant L as Production leader
    participant P as Leader peer output
    F->>L: OPEN, then snapshot request
    L->>P: ROOT and first LEAVES in 4,000-byte pieces
    F->>L: CHANGED burst before reading the reply
    alt Reply fits
        P-->>L: All pieces accepted
        L-->>F: Reading hints releases backpressure
        P->>F: Drain the reply in order
    else Output fills and both transports stall
        P-->>L: FULL, wait for ROOM
        Note over F,L: Both writers need a reader
    end
```

One maximum frame, ROOT and a full turn of hints total 1,053,790 bytes.
Rounding that conservative allowance up to 4 KiB gives 1,056,768 bytes.
The preceding turn and request normally drain earlier control traffic.
Keep the bound checked against the protocol sizes. It assumes the raw
turn protocol, one outstanding request and a working link. A client
pipelining requests indefinitely can still fill any bounded queue.

**A test that distinguishes the sizes.** Boot the production replicator
with [kvrretry](../../tests/kvrretry.c) as in [kvr.py](../../tests/kvr.py).
Use a scripted higher identity, answer the leader's OPEN with NONE and
take OVER. Read a reference snapshot, then repeat OPEN, take HAVE, ask
for the same snapshot and write 150,000 distinct 56-byte CHANGED frames
for an unknown store before reading. Include BYE after the hints. In the
short-write trial limit each peer write to 128 bytes, retaining the real
nonblocking device and EPOLLOUT handling. That makes the underlying
transport fill with fewer bytes. After two seconds the harness starts
reading even if the hint writer is still blocked. Check the second ROOT
and LEAVES byte for byte and wait for the second serve to finish.

| Peer ring | Device write limit | Peak bytes left after flush | Hints finished before reading | Hint write time |
|---|---:|---:|---|---:|
| 4 KiB | Native | 0 | Yes | 54 ms |
| 4 KiB | 128 B | 4,000 | No | 2,079 ms including intervention |
| 64 KiB | 128 B | 62,080 | No | 2,101 ms including intervention |
| 1,032 KiB | 128 B | 942,938 | Yes | 46 ms |
| 4 MiB | 128 B | 934,810 | Yes | 53 ms |

Both small rings reported FULL and the production cell was waiting.
Both recovered when the scripted peer read. Native transport buffering
hid this dependency. This is a controlled stress case with a scripted
writer, separate from the two-production-guest runs below.

## Ownership and memory

The [baseline](https://github.com/playbit/garden/blob/07a5be15/bedrock/port.c) reserved four 4 MiB arrays and
one 4 KiB array in BSS. [room.c](../../bedrock/room.c) counts absent
pages as machine commitments. The rings are charged to the machine.
Opening a port also reserves a [one-way Channel](../../bedrock/main.c)
for **input**. Its 16 records, the read scratch and device, kernel and
host queues are separate. All rings had zero private pages on an idle
hello boot. Writing around an empty ring eventually touches every page
even if no send ever waits. Reusing offset zero on empty avoids that
growth. It does not reclaim previously written pages.

I aligned the trial arrays to 4 KiB and counted their private resident
pages with `room_absent` at guest shutdown. I recorded bytes queued
before and after the immediate flush, positive short writes, EAGAIN,
refusals, bytes still queued at unbind and bytes discarded at disconnect.
These residency figures cover the storage under test, excluding unrelated
process and host VM memory. Reservation is the maximum output backing
promised, excluding common fields and alignment.

| Trial | Reserved for output, all five | Agent resident KiB, two boots | Peak retained agent bytes | Peak retained peer bytes in port-room |
|---|---:|---:|---:|---:|
| Baseline | 16,388 KiB | 4,096 / 4,096 | 1,576,976 | 4,194,304 |
| Uniform 4 KiB | 20 KiB | 4 / 4 | 4,000 | 4,096 |
| Uniform 64 KiB | 320 KiB | 4 / 64 | 64,000 | 65,536 |
| Direct write, one spill | 20 KiB | 4 / 4 | 4,000 | 4,000 |
| Direct write, pooled FIFO | 346,890 B plus combined page rounding | Shared | 64,000 | 64,000 |
| Uniform 1,032 KiB | 5,160 KiB | 4 / 1,032 | 1,056,488 | 1,056,768 |
| 1,032 KiB peer, 4 KiB others | 1,048 KiB | 4 / 4 | 4,000 | 1,056,768 |

The smaller rings all reset on empty. An earlier baseline boot under
heavier load left up to 4,193,952 agent bytes queued. Ordinary 1,000-row
direct replication left zero bytes after flush on both builds. It
touched 96 and 100 KiB across the two baseline peers and 4 KiB each
with the smaller sizes. The burst sender touched 4 MiB and 4 KiB
respectively.

**Storage on demand.** The direct variant tries the write synchronously
only when empty. On EAGAIN or a short write it accepts the message and
copies just the unwritten suffix into one demand-backed page. It refuses
the next send until empty. That eliminated output page touches for GPU
and vault, saving 8 KiB together. It still needs guaranteed space for a
suffix before allowing a partial write. A single spill also refuses
another one-byte knock behind any backlog. Keeping the byte ring
preserves short-send admission and a single write and error path.

**Reusing the [I/O pool](pooled-io.md).** I enabled the reverse direction
of the existing port Channel, kept Bedrock's SEND hold for the run and
used its FIFO for unwritten suffixes. A partial front record needs a byte
offset. Retain the object identity through unbind, release each record
once and wake waiters as a full FIFO gains a slot. The trial reserved
69,378 B per opened output direction before rounding and needed no
dedicated array. In the closure test all shared mailbox storage was
76 KiB resident compared with 32 KiB plus the separate ring. A full
FIFO can hold 16 one-byte knocks or 64,000 bulk bytes. Neither this
nor the single spill can guarantee the peer reply. Sharing the existing
input reservation would allow one direction to starve the other.

## Gateway, GPU and vault

Shared Apple M5 Max, macOS 27.2, 16 KiB host pages, Garden Linux 7.3.3
with 4 KiB pages, 2 GiB, four vCPUs, EL0 without nesting. Two headless
boots per row, in table order then reverse. Boot the compositor, gateway,
GPU, vault and inputbench. Each boot ran three passes of 1,000 vault
no-device requests with checked nonces, [portbench](../../tests/portbench.py)
PING 1,000 × 5, input 64 × 1 MiB × 3 and output eight full screenshots
× 5. Then repeat output three times with a 25 ms host read delay per
shot. Medians of passes, decimal MB/s. GPU is mean Bedrock send time
per one-byte knock over 14 calls per row, including clock overhead.
It excludes GPU execution and display latency.

| Output storage | PING µs | Input MB/s | SHOT MB/s | Delayed MB/s | Vault RTT µs | GPU µs |
|---|---:|---:|---:|---:|---:|---:|
| Baseline | 64.2 | 640 | 3,140 | 281 | 53.7 | 5.9 |
| 4 KiB | 62.2 | 615 | 2,913 | 278 | 52.5 | 6.9 |
| 64 KiB | 58.0 | 636 | 3,413 | 278 | 49.6 | 7.0 |
| One spill | 63.9 | 617 | 3,316 | 278 | 54.4 | 5.5 |
| Pooled FIFO | 75.7 | 591 | 2,115 | 278 | 58.6 | 6.0 |
| 1,032 KiB | 82.6 | 566 | 2,729 | 279 | 66.9 | 6.1 |
| Larger peer only | 56.8 | 656 | 3,499 | 282 | 49.5 | 5.8 |

The shared Mac varied substantially. Baseline SHOT passes ranged from
2,206 to 3,500 MB/s and the larger-peer-only trial from 3,240 to 3,822.
Even the two rows with identical 4 KiB agent code differ. These samples
establish working throughput and the effect of a slow reader. They do
not establish a speedup. [AgentPort](../../host/macos/agentport.swift)
can queue 64 MiB per client, so delaying reads alone need not fill
Bedrock. The raw peer test forces that condition.

Each boot carried seven one-byte knocks and 3,000 eight-byte vault
answers with zero bytes left after flush and no refusals. The GPU
wire uses shared memory. The [relay](../../src/sys/gpu.g) knocks on
an asleep transition and treats refusal as fatal. A wake from another
source can leave an old knock. The [host](../../host/macos/gpuring.c)
drains them together. Keep byte capacity for multiple knocks. The
[vault](../../src/sys/vault.g) uses ordinary send and retains its
existing page of capacity.

## Saturation, order and lifetime

The [gateway](../../src/sys/gateway.g) submits up to sixteen equal
4,000-byte pieces per doorbell. Its first piece includes the record
header and the short tail travels separately. Check capacity **before**
any write. A refusal must leave the state unchanged until the lock is
released, so every remaining equal piece is refused too. Retry the
first refusal with ROOM. On drain even a partial write can admit a
smaller send. Preserve the existing wakeup of all waiters. A rejected
port send owns no bytes in Bedrock and installs no ordinary Channel
offer. A ROOM registration can go away, an accepted suffix cannot.

[port-room.py](../../tests/port-room.py) passed on all variants including
the short remainder, cancelled writer, selecting writer and eight
verified MiB after resumption. The larger-peer-only run saw 192 refused
attempts, 267 positive short writes and 3,041 EAGAINs. The ring reached
exactly 1,056,768 bytes. In another trial a cell wrote numbered 4,000-byte
pieces to FULL and dropped its last peer handle before the host connected.
The host verified all 2,160,000 accepted bytes in order, including
1,056,000 still queued at unbind. All variants passed this check.
Keep pending output owned by the open console through EPOLLOUT even
after its Channel is unbound. Never retain a cell pointer across calls.

### Production replication

The baseline [kvr.py](https://github.com/playbit/garden/blob/07a5be15/tests/kvr.py)
used disposable disk pairs and waited for four completed serves including
a reference. The trial harness for smaller rings required a reference,
an observed peer FULL, a waiting replicator and fewer than nine
completed serves. Both sites stalled before either was
drained. One run per row. Drain timing
starts at the first read after both stalls and covers eight replies per
side, 16 MiB plus framing, including byte comparisons.

| Output storage | 150,000 revisions to last byte, ms | Undrained snapshots per side before stall | Drain ms | First resumed round ms |
|---|---:|---:|---:|---:|
| Baseline | 526 | 5 | 60.8 | 33.3 |
| 4 KiB | 474 | 1 | 29.6 | 23.3 |
| 64 KiB | 467 | 1 | 40.1 | 25.3 |
| One spill | 337 | 1 | 34.0 | 25.0 |
| Pooled FIFO | 314 | 1 | 41.8 | 18.3 |
| Larger peer only | 418 | 2 | 32.9 | 22.1 |

The burst exercises production hint logic on both sides. The follower
sent 8,400,042 bytes and the leader 98, in either orientation. The
two-sided snapshot test uses the production apps. Both owners refused
then recovered and the roots matched. The smaller peer rings reached
1,056,698 bytes apiece. Baseline and smaller sizes also passed the full
interruption at 14,000 bytes, reconnect, subsequent direct and live
owner rounds and tight-space recovery. The first 1,000-row direct
round took 55.93 and 50.24 ms and the live round 66.97 and 61.61 ms.
The Mac peer bridge may lose data on socket loss while the guest
console stays open. The endpoint-drop guarantee above assumes a
working transport.

## Build worker and disconnects

[Source](../../apps/source.c) retries SYS_E_FULL immediately up to its
existing deadline. The guest compiler consumes a separate nonblocking
pipe. The main thread must still be able to service WORKER_WRITE_KEY
between attempts. [buildport.py](../../tests/buildport.py) uses a raw
peer, so I also imported a fresh source copy and ran `garden src build`
with disposable disks and fresh profiles. The first two programs sent
401,775 bytes in 105 accepted calls, including the handshake. These
times include CLI, compilation and linking, one run per row.

| Storage | Peak left after flush, B | Retries | Resident output KiB | hello / clicker ms |
|---|---:|---:|---:|---:|
| Baseline | 100,000 | 0 | 396 | 809 / 1,200 |
| 4 KiB | 4,000 | 62 | 4 | 784 / 1,101 |
| 64 KiB | 64,000 | 32 | 64 | 751 / 1,051 |
| One spill | 4,000 | 73 | 4 | 750 / 1,065 |
| Pooled FIFO | 64,000 | 64 | Shared | 788 / 1,128 |
| 1,032 KiB | 100,000 | 0 | 108 | 824 / 1,186 |
| Larger peer only | 4,000 | 118 | 4 | 806 / 1,155 |

The larger test built tests.hello, sys.gateway, tests.fs_cross and
sys.compositor in sequence. Both transferred 15,498,979 bytes out and
2,845,488 back. Baseline output peaked at 351,936 retained bytes with
4 MiB resident and zero retries. The smaller pipe ring peaked at 4,000
with 4 KiB resident and 471 immediate retries in 3,883 accepted calls.
All four jobs completed. End-to-end seconds were 1.21, 19.76, 24.55
and 37.35 on the baseline and 1.14, 15.10, 32.98 and 64.95 on the
trial. The last two were slower. These single runs include compiler
time on a shared host and do not isolate that difference.

To isolate upload time on the two smaller jobs, I timed from the first
header submission to the last successful pipe write using Bedrock's
monotonic clock. Two more boots per layout in baseline, trial, trial,
baseline order gave the following results. Throughput covers both input
transfers, 401,774 bytes excluding the handshake. The pipe can still
contain data at the end of this interval.

| Ring | hello ms | clicker ms | Combined MB/s | Immediate retries |
|---|---:|---:|---:|---:|
| Baseline | 0.398 | 0.416 | 494 | 0 |
| 4 KiB | 0.449 | 0.556 | 400 | 134 |
| 4 KiB | 3.231 | 0.411 | 110 | 1,335 |
| Baseline | 0.268 | 0.398 | 603 | 0 |

The smaller pipe makes scheduling delays visible to the sender.
Progress held on four vCPUs. This is a real CPU cost even when the
transfer takes a small fraction of compile time. These short uploads
cannot explain or rule out a regression on the longer builds. If the
worker needs a stricter CPU budget, measure giving it the peer size
before considering a separate change to Source's wait policy.

On a separate boot I injected EPIPE at the build write after 32,017
bytes. Source reported a send failure, Bedrock discarded the 4,000-byte
failed write and the machine halted normally. Preserve the existing
disconnect path for the worker and the browser blob stream using the
peer slot. Close the descriptors, stop flushing, wake waiters so retries
see CLOSED and queue EOF after prior input once space permits. Releasing
the last receiver closes those transports. I did not run the browser.

## Hello

On the same M5 Max configuration as the gateway runs, alternate four
pairs of headless boots, reversing the order every pair. Keep the same
image inputs and substitute Bedrock built with the merge base's port
and KVTS sources (`6bc58d26`) for the baseline. Each boot of
[`tests/hello`](../../tests/hello.c) runs one million synchronous NOPs
and one million batched NOPs, 1,000 per doorbell. All eight boots
completed. Times are ns per operation in boot order within each row.

| Bedrock | Synchronous | Median | Batched | Median |
|---|---|---:|---|---:|
| Merge base | 1,730, 1,418, 1,380, 1,414 | 1,416 | 8, 7, 7, 7 | 7 |
| Smaller rings | 1,483, 1,423, 1,412, 1,371 | 1,417.5 | 7, 8, 8, 7 | 7.5 |

Hello checks the cost of the unchanged submission and completion path.
It does not exercise port throughput. The synchronous median difference
is small compared with the variation between boots.

## Other checks and scope

- The three [GPU clients](../../tests/gpu_client.c) exercised the two
  stream failures and ordered replies. There were 66,207 frames each way,
  264 one-byte knocks, no port refusals and 10.2 µs mean knock service
  time. The 60,000-request phase took 336 ms.
- [shot.py](../../tests/shot.py) passed concurrent, stalled and
  disconnected client checks. The gateway wrote 57,346,128 bytes with
  36 refusals and resumed PING and capture. The raw buildport exchange
  took 4.72 ms for 200 KiB each way.
- The trial used the normal warning-as-error build and ran hello on
  each layout. No new allocator, tuning API or retry timer was used.
- [port-room.py](../../tests/port-room.py) now crosses a 4 MiB burst
  with 1,053,790 bytes in 128-byte pieces. [kvr.py](../../tests/kvr.py)
  sends hints while the leader answers a snapshot request, then stalls
  both replicators after at least one undrained reply per side. Neither
  regression needs a diagnostic hook in Bedrock. With the peer ring
  reduced to 64 KiB as a control, the host timed out writing the burst
  before it could read the reply.

The capacity calculation above covers the raw replicator. A direct
[Source pack](../source-pack.md#backpressure-on-the-direct-byte-link)
can exceed the peer ring after a single WANT. Source now retains the
unsent bytes in its own share when that happens. That temporary cost,
up to ten 2 MiB blocks per direct publisher, is outside the fixed
Bedrock reservation in these tables.
