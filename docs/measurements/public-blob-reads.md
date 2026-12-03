# 2026-12-02, retained blobs over HTTP/3

The publisher and signed-out reader used separate Garden stores. The
[M5 Max MacBook](README.md#november-2026-mac-setups) used Wi-Fi. The
large-offset fixture ran on an M3 MacBook Air whose route used the active
Thunderbolt bridge. The access point ran on a dedicated t4g.small in
Oregon with a 120 GiB encrypted gp3 volume. Its instance role could
publish to the trial S3 bucket.
The anonymous read origin was CloudFront at `blobtest.blob.garden`.
[Fixture](../../tests/blob-transfer.py) · [Retained blob protocol](../../ap/protocol.md#retained-blobs-over-garden-blob2)

## Choosing the read origin

The Cloudflare zone had HTTP/3 enabled. The probes used the hostname for TLS
and pinned each connection to the same two edge addresses, `104.21.33.22`
and `172.67.157.156`. The two authoritative nameservers agreed on each ALPN
advertisement.

| Host and binding | DNS HTTPS ALPN | QUIC with ALPN `h3`, both addresses |
|---|---|---|
| `blob.garden`, direct R2 | `h2` | TLS handshake failure (alert 40) |
| `read.blob.garden`, Worker | `h3,h2` | Negotiated HTTP/3 |
| Same hostname temporarily bound to the same R2 bucket | `h2` | TLS handshake failure (alert 40) |
| Same hostname restored to the Worker | `h3,h2` | Negotiated HTTP/3 |

The apex served the correct kernel over TCP. Removing its manual HTTPS record
(`1 . alpn="h3,h2"`) produced the same DNS and handshake results immediately,
after 35 seconds, after 130 seconds and after 305 seconds. Restoring the record
also gave the same results. The failure occurred before an HTTP request could
reach the object cache. A separate QUIC client in Oregon reproduced it.

The same Oregon client received the 2,904,779-byte kernel over HTTP/3 from a
cold CloudFront edge (HIO52-P5). Both native Garden QUIC providers fetched
the complete kernel over HTTP/3 using the separately configured Amazon Root
CA 3, and both rejected it with an unrelated CA. The SHA-256 was
`6ce10efdd41a55f019e28e1cfbf3584ab320609e085bbf7557a8c0f75f1eb088`.
Unsigned direct S3 reads returned 403.

Fresh Chromium and a cache-bypassing Chromium request both received the
same kernel over HTTP/3 with identity encoding and a single wildcard CORS
header. A signed-out Garden guest in Chromium fetched a 64-byte descriptor
and its 2,097,169-byte payload as two CloudFront misses, sealed the blob,
reopened it and verified every byte. The response headers policy includes
both cache behaviors. The website built locally from an empty kernel cache
using the trial origin, passed all 20 runtime checksums and the source
archive checksum, and booted to the desktop.

## Publication and migration

The 20 MiB run interrupted the upload after 65,536 bytes. The publisher and
AP restarted, resumed from that offset and committed. A second reboot replayed
the receipt. With both the publisher and AP offline, the signed-out reader
fetched the descriptor and full payload through CloudFront, sealed them locally
and checked the original bytes. The AP sent 20,971,520 payload bytes and 64
descriptor bytes to S3. The highest AP RSS was 18,747,392 bytes. The publisher
VM used at most 318,489,632 bytes of physical memory and the reader 281,330,648.
The independently computed SHA-256 and Blob ID matched the
[original disk-backed 20 MiB fixture](blob-retention.md).

A separate probe requested a missing key from CloudFront, received 403,
and then published it. The same edge returned the complete object with
status 200 on the next GET, 155 ms after the write. This observation covers
one edge and one publication.

An existing disk store issued a receipt for the canonical three-byte
`abc` fixture. Two runs of the AWS exporter retained the original keys.
The first uploaded 3 payload bytes and 64 descriptor bytes. The second
reused them. An AP with a fresh private directory returned the original
receipt for a repeated PUT without a body. Independent HTTP/3 GETs on the
Mac verified both exported objects by length and SHA-256.
[Canonical fixtures](../../tests/blob-v1.json)

## Streaming to S3

On the same Oregon t4g.small, a separate AP fixture uploaded 33,554,449
bytes to real S3 with its private directory on a 1 MiB filesystem. The
first attempt ended 65,536 bytes into the second part. S3 had accepted
the first 16 MiB, and the AP's sole local file occupied 556 bytes of
contents. Preparing the upload, forwarding the prefix from an in-memory
client and observing the interruption took 388 ms. After reopening that
directory, the AP returned OFFSET 16,777,216 and sent the remaining
16,777,233 payload bytes. The checkpoint directory was empty after the
receipt. A fresh anonymous HTTP/3 GET through CloudFront verified the
entire SHA-256 `677a0c0bb587f2acce49a74f40703cc590bea2ca10335f726a5176288a2d0470`.
The full test, including the public read, took 1.53 seconds.

A 36 MiB Garden VM rehearsal used the streaming writer on a separate
loopback port on the same instance. The authenticated upload traversed an
SSH datagram relay. Public reads went directly to CloudFront. The guest was
revoked after sending 16,842,752 bytes. After both endpoints restarted,
the guest resumed at byte 16,777,216 and sent the remaining 20,971,520.
The AP reached 19,132,416 bytes peak RSS. A second publisher boot reopened
the receipt. With both the AP and publisher offline, a fresh signed-out
reader verified all 37,748,736 bytes, SHA-256
`2520211d92a191b1513ba782903e81034ac309b9e27d3f84eafe77c7987b5a4e`.
The guest took 71 seconds from reopening the cached base to confirming the
download and local seal. A separate standalone macOS HTTP/3 GET and hash of
the same object took 6.38 seconds (LAX54-P8, cache miss). These timings
include different amounts of local work and were taken under heavy host load.

## 100 GiB rehearsal

The Garden publisher sealed 107,374,182,400 bytes, SHA-256
`6021f437403bea4ab39420790686ea3389a84b1bf771cc7db74181ffb09f6ae3`,
Blob ID `240809668e0faa878e373ffa2aa7ba1b35479bacc371dd5d19f9724f636a3440`.
The original disk writer resumed after revocation at byte 4,295,032,832,
and after a later runner interruption at byte 64,387,842,048.

During the change to a streaming writer, an importer on the Oregon AP
compared the surviving prefix byte for byte with the independent tensor
pattern while sending it to S3. The first 76,554,436,608 bytes took
834 seconds. After stopping the disk writer, two more parts took 0.46
seconds. S3 ListParts confirmed all 4,565 part numbers, sizes and ETags.
The reopened publisher resumed at byte 76,587,991,040, repeating only
the 11,909,120 bytes after the last complete part in the old file.
The streaming writer's private checkpoint occupied 1,135,135 bytes.
The 100 GiB upload was stopped at a confirmed 91,687,485,440 bytes when
the acceptance fixture was reduced. This run never issued a receipt.
After the smaller fixture passed, S3 confirmed removal of its 5,465
unpublished parts.

## Smallest large-offset rehearsal

`tests/blob-transfer.py --large-offset` writes a 4,311,744,514-byte
safetensors file. Its SHA-256 is
`0897c106a6174843edac10493d9a964975b5a64fb14674f7801a02a85585f81a`
and its Blob ID is
`9b43b187dfa1658b8ca4eb7da3e5ccd73b9e66f00c4acf5d9ba17900f8eaf5e9`.
With the production 16 MiB part size, byte 4,311,744,512 is the first
durable offset above 4 GiB. The two extra bytes exercise an unfinished
part and data the publisher has yet to send.

The AP sent 4,311,744,513 payload bytes before revocation and persisted
a 63,921-byte checkpoint. After both endpoints restarted, the publisher
resumed at 4,311,744,512. The AP sent the final two payload bytes and
the 64-byte descriptor to S3. S3 reported a 258-part payload of exactly
4,311,744,514 bytes. A second publisher boot reopened the original
receipt. A fresh signed-out profile discovered the CloudFront origin and
its upload was denied. The reader then rebooted with the AP offline.

The signed-out Air fetched both objects over HTTP/3, sealed the payload
and checked its hash, descriptor, boundary ranges and EOF. The cached-base
lookup at 14:51:05 PST through full verification at 15:08:09 took 1,024 s
(33.7 Mbit/s including local work). The AP peaked at 27,607,040 bytes RSS
with both trial publishers active. The publisher and reader VMs reached
peak physical footprints of 2,151,501,448 and 2,163,134,040 bytes. Their
disks occupied 4,316,573,696 and 4,315,848,704 bytes respectively.

The temporary S3 prefix metrics reported eight descriptor requests and
167 payload requests by 15:11 PST, including 162 payload PUTs. That
snapshot captured only part of the 258-part upload. The byte counts
above come from the AP's request bodies and the guest's verified seal.

## Small upload through the live AWS writer

While the 100 GiB publisher was running, a second test account uploaded
two 64 MiB synthetic blobs sequentially through the same UDP port, AP
process and S3 bucket. Both clients used 2 KiB writes on one QUIC stream
and waited for the receipt covering their descriptor. The Garden client
read its sealed model from the guest store. The macOS control used
quic-go and a precomputed payload in memory.

| Publisher | Start through receipt | Rate | OFFSET through receipt |
|---|---:|---:|---:|
| macOS quic-go | 4.396 s | 122.1 Mbit/s | 4.155 s |
| Garden VM, C QUIC provider | 26.723 s | 20.1 Mbit/s | 26.217 s |

The macOS run included QUIC setup and authentication and reported a 36 ms
smoothed RTT. The Garden timer began when the host requested publication
of the sealed model. It includes local pin verification. In a separate
15-second sample with only the large publisher active, the AP consumed
10.6% of one vCPU. The instance received 27.5 Mbit/s and Linux recorded
zero UDP receive-buffer drops. The result locates a throughput gap on
the Garden side, which includes its store, cell communication, QUIC
implementation and VM networking.

A diagnostic build timed the guest's upload calls using the architectural
counter. Feeding a 65 MiB model to the stream took 15.21 s. Reading the
sealed file took 0.05 s, successful 2 KiB QUIC calls took 11.35 s,
rejected writes took 0.05 s, and 4,498 checks for an AP reply took 1.63 s.
These are caller wall times, including scheduling and work in the provider.
All 338 full-queue retries and 139 QUIC flow-control reports occurred
within the first 4 MiB. The send ring grew to 1 MiB and the largest
observed unacknowledged prefix was 274,432 bytes. The provider reported
zero local UDP send-buffer drops and zero packets declared lost through
the 64 MiB sample. The signed receipt arrived after 16.10 s including setup.

Four more uploads used 32 MiB each and the same 4 GiB VM configuration.
Changing the maximum size of a caller write from 2,048 to 3,840 bytes
reduced the successful local calls per 16 KiB read from eight to five.
From OFFSET to receipt, the rates in run order were 18.0 Mbit/s
(3,840 bytes), 20.9 and 32.7 Mbit/s (2,048), and 50.4 Mbit/s (3,840).
The run-to-run variation prevents attributing a sustained speedup to the
larger message. It also added 19.8 MiB of BSS to the compiled G worker
and 12.3 MiB to its caller. The trial image retained 2,048-byte writes.

On `mbm1`, the route to Oregon used the Belkin USB-C adapter at 1000baseT
full duplex. Wi-Fi was inactive. While the Air uploaded its boundary model,
a second account sent four distinct 32 MiB blobs through the same AP and
bucket. Both clients used 2 KiB writes and checked their receipts. Each
Garden VM had 2 GiB of RAM and four vCPUs.

| Run order on Ethernet | Start through receipt | Rate | OFFSET through receipt |
|---|---:|---:|---:|
| Native macOS | 1.240 s | 216.5 Mbit/s | 1.039 s |
| Garden | 8.578 s | 31.3 Mbit/s | 8.256 s |
| Garden | 8.464 s | 31.7 Mbit/s | 8.153 s |
| Native macOS | 1.147 s | 234.1 Mbit/s | 0.983 s |

Both native connections measured a 26 ms smoothed RTT and reported zero
packets lost. The gap persisted on a quiet, wired machine. Repeating the
local write-size experiment on this host with four 32 MiB uploads and 4 GiB
VMs gave 32.9, 40.8, 40.5 and 32.4 Mbit/s from OFFSET to receipt, in
2,048 / 3,840 / 3,840 / 2,048-byte order. Larger messages improved that
section by about 25% on Ethernet.

## Upload send window

A Garden C caller sent 16 MiB over one QUIC stream to an independent
quic-go peer on the Mac. The peer checked every byte and confirmed delivery
over the same stream. VZ provided four CPUs and 2 GiB of guest RAM. The
peer delayed its replies by 35 ms. The 100 GiB rehearsal was running on
the same Mac.

With fixed send rings, two alternating trials at 64 KiB delivered
13.4 and 14.1 Mbit/s. The same trials at 512 KiB delivered 22.8 and
24.6 Mbit/s. At 35 ms, a fixed 64 KiB of unacknowledged data puts a
theoretical ceiling of 15 Mbit/s on a single stream.

In a later pair of comparisons, the adaptive sender with its final
library arena delivered 4.4 and 8.4 Mbit/s. The original sender delivered
8.9 Mbit/s in one trial and exceeded the 40-second deadline in the other.
The caller made 26,568 and 27,026 supervisor exits with adaptive buffering
and 65,672 in the completed baseline. The Mac's one-minute load average
exceeded 400 during this series. The elapsed times varied too widely to
establish sustained throughput on this link.

A separate Garden run dropped the first connection's full-size application
packets until the caller had queued 68 KiB. The caller then used a second
connection to release the gate and verified the original stream's complete
1 MiB echo, including the retransmitted prefix. Run the case with
`gmake quic-echo QUIC_CASE=sendwindow` for the C provider.

A guest check exercised all 32 stream slots with simulated ACKs and real
Garden Memory mappings. At exactly 48 MiB of mapped send rings, a full
stream returned AGAIN, another stream sent and acknowledged new bytes,
and releasing one ring let the blocked stream grow and resume. Closing
the rings released the full allocation. The per-stream 16 MiB ceiling
covers 2.5 Gbit/s at 35 ms. Allocating that ceiling for all 32 streams
would require 512 MiB. The run's slot memory share was 216 MiB.

The original 2 MiB library arena held 6,000 unacknowledged packets in
ngtcp2's retransmission table before allocation failed. Each packet held
one STREAM frame. The same guest check retained 51,200 packets with the
24 MiB arena, using 17,891,312 bytes at peak and zero after teardown.
At 1 KiB of application data per packet, those records cover 50 MiB,
the sum of all 32 starting rings and the additional send-ring budget.

The G provider packaged with Garden.app retained up to 128 unacknowledged
STREAM frames per stream (115.5 KiB of full-sized payloads) plus 8 KiB of
queued bytes. Reusing the packet engine's retransmission copies increased
total static storage by 512 bytes across all 32 stream slots. The supervisor
measured 1,816 KiB peak resident memory during a verified transfer and
3,288 KiB with four connections. All seven vectors and the loss, reordering
and backpressure peer cases passed. With 35 ms added to the 1 MiB upload,
two original samples delivered 120,496 and 140,682 bytes/s. Two final
samples delivered 174,224 and 125,599 bytes/s on the same loaded Mac.

## Download receive window

A quic-go peer sent 8 MiB on one stream to the C provider in a Garden VM on
the same Mac. It delayed server datagrams by 35 ms. The guest used WAIT_READ,
checked every byte and confirmed receipt. The peer counted each interval
from STREAM_DATA_BLOCKED to a MAX_STREAM_DATA frame granting more credit.

| Receive buffer, in run order | Elapsed | Credit stalls | Time blocked | Smoothed RTT | Peer packets declared lost |
|---|---:|---:|---:|---:|---:|
| 64 KiB linear | 6.730 s | 441 | 5.465 s | 37 ms | 0 |
| 512 KiB ring | 3.081 s | 23 | 1.131 s | 41 ms | 123 |
| 512 KiB ring | 2.670 s | 22 | 0.887 s | 39 ms | 70 |
| 64 KiB linear | 6.465 s | 420 | 5.458 s | 36 ms | 0 |

In a second comparison, the application producing the bytes paused for
5 ms after each 8 KiB write. Both peers measured a 37 ms round trip and
zero packets lost. The 64 KiB receiver took 6.473 s with 435 credit
stalls totaling 1.774 s. The 512 KiB receiver took 5.273 s with zero
credit stalls.

The two 64 KiB runs copied 45,373,391 and 53,208,004 bytes of unread
data to the front of the buffer. The ring advances the read position
without copying any unread bytes. It still needs 4,103 and 4,109 READ
responses for the 8 MiB payload. The C provider's static data and BSS
increase by 14 MiB plus 256 bytes of stream positions across four
connections. Each can advertise 4 MiB to its eight streams. At a 35 ms
round trip, 512 KiB of stream credit permits at most about 120 Mbit/s
before packet and application overhead.

A guest check filled all 32 receive rings, wrapping each at a different
byte. It checked every byte, rejected one extra byte, accepted a FIN on
the full ring and returned exactly 512 KiB of connection credit per reset.

In a separate Garden boot, a G producer fed 36 MiB in 3,840-byte chunks
directly to the same filesystem receive routine used by public downloads.
Appending took 329 ms. The final SHA-256 check, sync and seal took 76 ms
and produced the expected BlobID. This test excludes HTTP/3 and transport
messages between cells.
