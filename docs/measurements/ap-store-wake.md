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

Milliseconds, median (range). The first guest led both pairs. The
changed binary was built at `42f7ba8a`, including the cancellation fix.

| Writes | AP | Remote APPLY | Last activity | Total Sends | Total bytes |
|---|---|---:|---:|---:|---:|
| Six singles | Stock | 1,415.2 (1,009.3–1,419.9) | 2,921.7 (2,424.1–3,032.2) | 107 | 14,725 |
| Six singles | Channel wake | 44.0 (38.6–83.6) | 60.7 (54.0–147.7) | 107 | 14,725 |
| Three concurrent pairs | Stock | 2,827.2 (2,632.7–2,831.9) | 4,431.6 (4,246.5–4,447.1) | 87 | 18,129 |
| Three concurrent pairs | Channel wake | 80.5 (71.4–108.6) | 94.1 (87.1–120.0) | 97 | 19,275 |

The concurrent trials used ten more Sends and 1,146 more bytes (6.3%).
The first two concurrent pairs each sent five extra records. The third
sent the same 29 records and 6,659 bytes on both builds.

Sample `garden cells` on each side eight seconds apart after settling.
Both runs had two store Joins, zero idle Sends and zero idle exits from
KVR and the vault. AP exits rose from 206 to 240–242 per guest (25.75 to
30–30.25/s) with the additional Channel in the wait. QUIC had 1,377–1,379
exits before and 1,359–1,376 after. The provider still wakes an idle read
every 200 ms. Held memory in MiB at the end was unchanged at display
precision on both guests. QUIC held 5.7, AP 3.5, vault 5.3 and KVR 9.0.
The AP binary grew from 767,676 to 772,348 bytes.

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
