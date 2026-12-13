# 2026-12-12, AP wakeups and Channel throughput

Use the [Arm AES machines and route](network-aes.md). Linux 7.3.3,
4 KiB guest and 16 KiB host pages, four vCPUs, 2 GiB, EL0, no nesting.
Both M4 Pro minis used Thunderbolt Bridge (bridge0, 1,500-byte MTU)
with the Go AP at `5ece083` on mini 1 and a UDP forwarder on mini 2
for VZ NAT. SSH carried orchestration only. The shared M5 Max ran both
VMs and the fixture with its cut socket. Both workloads use disposable
same-account profiles, sealed frames and the real QUIC provider.

## Reproduction

After `gmake`, set up the [AP fixture](../../ap/guest.md#channels-between-instances).
Run `tools/sharing/test-ap-link.py --host "$(ipconfig getifaddr en0)"`
with the documented environment. Add `--benchmark` for three 512-record
trials. The default times 64 before testing recovery. Warm up with
the opening exchange and four echoes straddling the split. Time 100
sequential eight-byte round trips and a separate transfer of checked
4,000-byte records, including the receiver's final reply. The timed
intervals exclude boot, authentication, Join and key confirmation.
The long transfer is 2,048,000 useful bytes.

## Paired results

Compare main `45b9f3cd`, the [tuned provider](quic-stream.md) with
interruptible reads and one record in flight (`7ae762f9`), and the same
provider with four records. Cycle through the builds three times.
Each sample uses a fresh pair. Report median (range), with RTT in ms
and rates in MiB/s. The fixture logs encrypted frames throughout.
The minis used the four-credit build before the reconnect-only
renewal fix. No link was cut during timing.

| Two minis | Mean RTT | Useful MiB/s |
|---|---:|---:|
| Main, 64 records | 11.018 (10.421–12.434) | 0.137 (0.136–0.139) |
| Event wait, 64 | 4.036 (3.865–4.284) | 0.615 (0.551–0.767) |
| Four credits, 64 | 3.666 (3.542–4.062) | 3.739 (3.479–3.761) |
| Four credits, 512 | 3.852 (3.020–4.127) | 5.509 (2.594–5.563) |

The short four-credit trial gave median p50/p95/p99 of
3.668/4.533/4.881 ms across boots, taking the nearest rank in each
boot. Per-boot p99 ranged from 4.599 to 6.906 ms. The 512-record test
had a slow transfer at 2.594 MiB/s. Keep it in the range.

| Two VMs on the M5 Max | Mean RTT | Useful MiB/s |
|---|---:|---:|
| Main, 64 records | 7.509 (6.612–7.538) | 0.143 (0.143–0.165) |
| Event wait, 64 | 1.156 (1.058–1.376) | 1.913 (1.865–2.352) |
| Four credits, 64 | 1.136 (1.082–1.572) | 5.463 (4.590–5.646) |
| Four credits, 512 | 1.123 (1.000–1.741) | 4.500 (4.494–4.641) |

On this Mac the three longer trials followed the short cycles.
The 64-record four-credit trial gave median p50/p95/p99 of
1.036/1.989/2.382 ms, with p99 ranging from 1.604 to 2.413 ms.
Use the short transfers to compare with the original baseline and
the longer ones to judge sustained rates.

## Attribution

[Arm AES](network-aes.md#alternating-builds) and [QUIC](quic-stream.md)
have separate comparisons. In the latter cycle the third variant
added the event wait and sent ready frames while receipts were pending.
Between minis this took the single-credit link from 0.412 to 0.646
(0.538–0.724) MiB/s, and mean RTT from 7.499 to 4.234 (3.801–4.715) ms.
Locally the change was 0.222 to 0.932 (0.776–1.228) MiB/s and 17.099 to
3.689 (1.287–4.704) ms. The polling control varied particularly widely.

An earlier alternating 512-record comparison on the minis gave 0.577
(0.532–0.692) MiB/s with event waits and one credit, 5.316
(5.272–5.357) with four. The corresponding local figures were
0.765 (0.759–1.657) and 3.235 (1.675–4.536). A host log check in
this series mistook the kernel's `default:` for a fault after a short
transfer. Checked both consoles, corrected the match and finished the
cycle, keeping that sample.

For idle cost, alternate the polling and event-driven versions with
Arm AES and the original QUIC windows, one credit each. Sleep the sender
for 13 seconds after the timed run, leaving renewals active. Starting
one second into the pause, subtract host `ps` CPU times ten seconds
apart for the two new Virtualization processes. Three pairs used
0.54 (0.53–0.54) vs 0.47 (0.46–0.48) CPU seconds together. GardenVM
runners showed no increment at this precision. Each Virtualization
process reported 454–470 MiB RSS at the end. In the four-credit build
each link cell reserves nine lanes with four 4,168-byte record slots
each. The lane array grows by about 110 KiB. The AP queues stay at
four frames. One local send per direction can be blocked.

## Native ceiling

Repeat the [native split-frame control](network-aes.md#controls)
directly across bridge0 without the fixture's input observer. Replace
the group barrier with a rolling limit. After filling the window, wait
for one checked 40-byte reply before sending another pair of frames.
Warm up with 128 split records, then time 8,192, draining every reply.
This models the framing and outstanding count, excluding the link
state machine and forwarder.

| Window | Completed | Useful MiB/s |
|---|---:|---:|
| 4 | 3/3 | 28.110 (27.747–28.208) |
| 6 | 2/3 | 31.514 and 31.737 |
| 8 | 0/3 | No completed run |

At four the sender used 1.61–1.65 CPU seconds and the relay harness's
children 3.02–3.31 CPU seconds including setup and warmup. Larger bursts
hit Unavailable or stream cancellation. Four split records already
represent eight frames, the relay's per-destination queue bound.

As a separate control, three alternating cycles without the logging
observer, still using the forwarder and both VMs, gave 0.226 (0.186–0.258),
0.452 (0.445–0.469), 0.499 (0.459–0.515), 0.755 (0.679–0.799) and
3.213 (2.193–3.755) MiB/s at 64 records for main, AES, tuned QUIC,
event wait and four credits respectively. At 512 the last variant
reached 5.409 (3.865–5.844). Removing the observer did little for the
long guest transfer.

100 MiB/s would need 26,214 records/s. Four records would have to
complete a delivery-credit cycle in 153 µs on average at saturation.
At 5.509 MiB/s the same four credits cover 2.77 ms. Even with no AP
framing, the [current packet pacer](quic-stream.md) allows roughly
9.77 MiB/s of full STREAM payload. The native direct QUIC reference
reached 84.3 MiB/s. The TCP control measures a different path, with
neither packet protection nor a second relay leg. These results give
no evidence that replacing the Go server alone can meet the target.
