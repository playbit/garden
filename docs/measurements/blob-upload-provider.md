# 2026-12-03, Garden upload throughput and macOS virtual networking

## Native and virtualized reference

The same quic-go reference uploaded fresh blobs to one Oregon Garden AP from
mbm1's gigabit Ethernet interface. Native macOS and three virtual machine
configurations ran serially in alternating order. Each Linux guest ran the
reference as PID 1, with the same kernel, binary, virtio NIC, MAC address,
four vCPUs and 2 GiB RAM. Only the network attachment varied. Apple NAT is
Garden's ordinary VZ attachment. The explicit vmnet case used a shared-mode
vmnet network. The userspace case sent raw Ethernet frames over a connected
datagram socket to Lima's gVisor network stack.
[Apple file-handle attachment](https://developer.apple.com/documentation/virtualization/vzfilehandlenetworkdeviceattachment)
· [Lima network implementation](https://github.com/lima-vm/lima/blob/v2.2.0/pkg/networks/usernet/gvproxy.go)

| Reference client | 8 MiB start to receipt | 32 MiB start to receipt | 32 MiB throughput | AP arrival rate over MiB 4–8 of the 32 MiB run |
|---|---:|---:|---:|---:|
| Native macOS | 0.877 s | 1.173 s | 229 Mbit/s | 592 Mbit/s |
| Linux PID 1, Apple NAT | 0.813 s | 1.128 s | 238 Mbit/s | 763 Mbit/s |
| Linux PID 1, explicit vmnet | 0.827 s | 1.080 s | 249 Mbit/s | 764 Mbit/s |
| Linux PID 1, userspace network | 0.833 s | 1.179 s | 228 Mbit/s | 771 Mbit/s |

These are medians of four 8 MiB runs and three 32 MiB runs per configuration.
All 28 uploads received the expected receipt from offset zero. Whole-transfer
time includes dialing, authentication, slow start, streaming to S3, publication
through CloudFront and receiving the acknowledgment. VM boot, DHCP, fixture
generation and pre-hashing preceded the timed section. All four configurations
completed a median 32 MiB upload within 8% of the native macOS time. Individual runs
varied, including a 2.039 s userspace-network run at 8 MiB. The comparison
measures the cost of each complete network path for this workload. It also
changes operating systems when comparing a VM to native macOS.

The AP measured payload arrival from cumulative byte counts and monotonic
timestamps at each MiB crossing. Short intervals include bytes buffered by
QUIC while the application is busy. Use full-transfer times and later
intervals to interpret a peak near an S3 part boundary.
[Hardware, timing definitions and the previous Garden comparison](wired-blob-uploads.md)

## Uploading from Garden

The original sevenfold difference was measured with Garden's C QUIC
provider. On that path the G blob publisher now fills a reusable 64 KiB
Memory window from the sealed record. One request lets the
provider copy the bytes into its retransmission ring. An accepted window
takes the place of 32 synchronous 2 KiB writes. The publisher checks for
AP errors after at most 256 KiB, on a blocked write, and before COMMIT.
The provider uses wolfCrypt's Arm implementation for packet protection,
submits up to 32 ordinary UDP send operations per doorbell, and checks
each result. The wired measurements below used an interpolated packet
clock. After a scheduling delay, that clock could start a new handshake
with a stale timestamp. The corrected provider takes one supervisor
monotonic sample per event that needs it. Packet timing, caller waits
and the absolute UDP alarm now share that clock. A subsequent local run
measured the [cost on resumed uploads](quic-event-clock.md).
[Caller contract and memory budgets](../quic.md#caller-contract)

All runs below used the ordinary 2 GiB VM on wired mbm1 and the same
Oregon AP as the native macOS control. Each upload started at offset
zero and checked its own retained receipt. The smaller test shows a
change quickly. At 64 MiB the last 48 MiB are large enough to show
whether an early burst persists across S3 parts.

| Median over three fresh uploads | Garden C provider | Native quic-go |
|---|---:|---:|
| 5 MiB, AP arrival over the last 2 MiB | 530 Mbit/s | 548 Mbit/s |
| 5 MiB, whole upload | 0.862 s | 0.742 s |
| 32 MiB, AP arrival over the last 16 MiB | 507 Mbit/s | 561 Mbit/s |
| 32 MiB, whole upload | 1.362 s | 1.151 s |
| 32 MiB, dial to verified receipt | 1.203 s | 1.151 s |
| 64 MiB, AP arrival over the last 48 MiB | 602 Mbit/s | 576 Mbit/s |
| 64 MiB, AP arrival from first to last payload | 481 Mbit/s | 484 Mbit/s |
| 64 MiB, whole upload | 1.882 s | 1.634 s |
| 64 MiB, dial to verified receipt | 1.714 s | 1.634 s |

The original 32 MiB comparison took 8.41 s in Garden and 1.10 s in
quic-go. The optimized Garden path was 6.2 times faster at that size.
The last-48-MiB intervals ranged from 602–609 Mbit/s in Garden and
572–579 Mbit/s in the reference. Repeats during tuning put the two
implementations within 1% of each other in that interval. Both complete
the same storage and publication steps at the AP. Garden's whole-upload
clock starts with the request to publish a sealed record and ends after the
receipt is saved and the upload pin released. The reference computes the
hash before dialing and stops when it verifies the receipt.

A separately instrumented Garden build measured the dial-to-receipt rows
with the guest counter. In three 64 MiB runs, its two full pin checks took
a median 105 and 104 ms. The fixture verifies the object before durably
queuing the upload and verifies the pending job before dispatch, including
on reboot. At 5 MiB those checks took 10.4 and 9.7 ms and dial to verified
receipt took 0.787 s. Medians from separately timed builds need not add up.

The G QUIC provider packaged with Garden.app uses the inline protocol.
A separate 1 MiB control through that provider measured 7.0 Mbit/s from
first to last payload at the AP and 4.46 Mbit/s through receipt.

## Which changes affected throughput

- With 2 KiB writes, fewer clock and timer calls and batching UDP
  raised the 8 MiB diagnostic from about 35 to 59 Mbit/s.
  With a 32 KiB publisher window, Arm crypto raised payload throughput
  from 206 to 328 Mbit/s. Packet construction fell from 44% to 9% of the
  measured provider time.
- With 64 KiB windows, a 64 MiB comparison at fixed 1,200-byte packets
  gave 398 Mbit/s with eight packets per doorbell. Batches of 32 gave
  569 Mbit/s (517–573). Enabling path MTU discovery as well gave
  569 Mbit/s (531–619). The implementation keeps 1,200-byte packets.
- Relaxing the 64 KiB unsent queue produced 927–955 Mbit/s during an
  early burst of prefetched bytes. It slowed the last 48 MiB to about
  510 Mbit/s, compared with 568–574 with the existing cap. The 16 MiB
  per-stream limit on unacknowledged data and the 48 MiB cell allocation
  budget still apply. The new 64 KiB window belongs to the publisher.

The fixture also interrupted a 1,048,613-byte upload, restarted the AP and
publisher, resumed at byte 65,536, reopened the saved receipt, and verified
the download in a separate signed-out Garden. Both QUIC providers passed,
including the final 37-byte chunk. An ownership check reused one Memory
object for 65,537 accepted and 65,537 refused gifts. The receiver got
read-only access, the sender kept its original writable mapping and both
cells released all Memory objects.

## Guest hello

One before/after boot on the usual M5 Max host used macOS 27.2, 16 KiB Mac
pages, Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB RAM and EL0 cells
with nesting disabled. Each boot checked the cell counter against the
supervisor clock over one million synchronous NOPs and one million
batched NOPs. The baseline measured 24,028 ns per synchronous round trip
and 29 ns per batched operation. With the QUIC batch sender present the
same hello measured 25,185 ns and 27 ns. Both cells exited successfully.
The QUIC benchmark exercises the new batch call. Hello exercises the
existing common runtime.
