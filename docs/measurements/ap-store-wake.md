# 2026-12-15, selected store wakeup, time to remote APPLY

Two offscreen VZ guests on one M5 Max running macOS 27.2, 16 KiB host
pages. Each guest ran Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB,
EL0 cells and no nesting. Both connected to the same local Go AP fixture
through VZ NAT. The only binary varied was Garden AP. Both builds use the
ordinary two-peer selection, vault, KVR and QUIC provider.

The old AP checked KVR output after a network read. An empty WaitRead
can take 200 ms, repeatedly on the path from CHANGED to the last ACK.
The new AP waits for either Channel and interrupts that read on local
output. The provider still owns the timeout.

## Method

Run stock then changed, each with fresh disks and the same disposable
account so the keyed indexes match. After election, start the existing
vault edit client in a new compartment per write. Alternate writers for
six writes, then start both in parallel three times. Each edit adds one
key. Time from the host starting the client through KVR reporting one
entry applied by the opposite owner, on both sides for concurrent writes.
This includes process launch and console observation (1 ms poll). The
separate packaged account test checks durable roots after offline reopen.

Count directed store Send records in both directions at the relay, including
the four-byte length and excluding receipts, forwarded copies and transport
overhead. Sample every 10 ms after APPLY and wait for 1.2 s without another
Send between trials. Last activity is the later of observed APPLY and the
last observed Send. It excludes the quiet interval.

## Results

Milliseconds, median (range). The second guest led both pairs.

| Writes | AP | Remote APPLY | Last activity | Total Sends | Total bytes |
|---|---|---:|---:|---:|---:|
| Six singles | Stock | 1,421.1 (1,014.8–1,444.0) | 2,835.6 (2,614.2–3,059.8) | 107 | 14,725 |
| Six singles | Channel wake | 39.0 (34.1–45.4) | 53.8 (48.8–60.7) | 107 | 14,725 |
| Three concurrent pairs | Stock | 3,635.7 (3,626.2–4,053.1) | 5,236.6 (5,235.4–5,654.8) | 101 | 17,809 |
| Three concurrent pairs | Channel wake | 67.2 (59.1–95.8) | 79.2 (70.9–111.3) | 95 | 19,105 |

The concurrent trials used six fewer Sends and 1,296 more bytes. Their
pulls moved larger batches in fewer frames. The wire format is unchanged.

Sample `garden cells` on each side eight seconds apart after settling.
Both runs had two store Joins, zero idle Sends and zero idle exits from
KVR and the vault. AP exits rose from 200 to 240 per guest (25 to 30/s)
with the additional Channel in the wait. QUIC had 1,358–1,360 exits
before and 1,360 after. The provider still wakes an idle read every 200 ms.
Held memory in MiB at the end was unchanged at display precision on both
guests. QUIC held 5.7, AP 3.5, vault 5.3 and KVR 9.0. The AP binary grew
from 767,676 to 772,460 bytes.

## Reproduce

Save `_build/apps/gardenap.g.bin` as `_build/stock-ap.bin` after
`gmake -j12` at `f47a7a9c` (same code as the measured `cd805b43`).
Build this change in the same checkout. Build the
[AP test fixture](../../ap/guest.md#run-two-gardens) at garden-ap
`5ece0831` and set `GARDEN_AP_FIXTURE` to its absolute path.
Use an interface reachable from the guests.

```sh
gmake -j12
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 -B tools/sharing/measure-store-wake.py "$(ipconfig getifaddr en0)" \
    _build/stock-ap.bin _build/apps/gardenap.g.bin
```

Fresh accounts, election order, concurrent write order and tree shape can
change the number and size of frames. These measurements cover a local
relay and small edits. They give no WAN latency or peak memory bound.
