# 2026-12-25, synchronous project edits, time to a verified peer read

For [M12–13](../file_system_plan.md#versioned-directories), a writer on
one Mac mini changed Weather station's display. A client on another
mini waited for the revision, looked up the File ID and read the new
bytes. The sender received confirmation in **41.547 ms at the median**
over 128 edits. The slowest confirmation took 1,994.575 ms. Both owners
used synchronous publication. The fastest sender close alone took
10.293 ms, ruling out sub-millisecond visibility from the start of
these edits on this path.

## What the clocks measure

```mermaid
sequenceDiagram
  participant S as Sending transport
  participant W as Writer and local reader
  participant P as Receiving transport and owner
  participant R as Peer reader
  S->>W: Start edit 0
  W->>W: Replace display 101 with −480 LF and close SYNC
  W->>W: WAIT, look up, verify bytes and close
  W-->>S: Latest group description
  S->>P: Key, length and 137-byte group
  P->>P: Validate, commit synchronously and install
  par Publication reply
    P-->>S: A
  and Client checks
    P-->>R: WAIT returns on revision change
    R->>R: Look up, verify bytes and close
    R-->>P: Done
  end
  P-->>S: R
```

The sending transport starts its clock **before** releasing the writer
to look up, replace and stage the new value. It samples the same clock
upon receiving the checked group description, upon receiving A and
upon receiving R. Each time is cumulative from the trigger. The owner
reads and hashes the immutable record for the description. The receiver
returns A after synchronous store completion and installation. It sends
R after A and after the reader finishes. The reader can run before A
arrives. The interval between replies cannot isolate the time to read.

R gives an upper bound on elapsed time to verified bytes, including
coordination and the return path. No subtraction across machines.
The sender separately times just the SYNC close. The receiving client
separately times lookup through byte comparison after WAIT, excluding
WAIT and close. No clock here isolates the receiving disk flush or the
first instant the bytes became readable.

## Results

Guest monotonic clocks, nearest-rank p50 / p95 / p99 in milliseconds.
The two-mini column pools two 64-edit runs. The one-mini control used
two VMs for one 64-edit run. Each run began with 40 one-byte echo
round trips on the connected channel, giving 80 and 40 echoes.
With 64 or fewer samples p99 is the maximum.

| Interval | Two minis | One mini |
|---|---:|---:|
| Echo round trip | 7.271 / 9.865 / 1099.156 | 0.097 / 0.166 / 0.236 |
| Writer SYNC close | 12.697 / 16.760 / 22.562 | 17.791 / 20.282 / 33.291 |
| Trigger to group description | 14.753 / 19.723 / 24.536 | 20.343 / 26.164 / 33.719 |
| Trigger to A | 38.768 / 121.101 / 638.260 | 39.952 / 45.039 / 56.002 |
| Trigger to R | 41.547 / 137.915 / 1527.736 | 42.118 / 48.632 / 68.049 |
| Peer lookup, read and compare | 2.041 / 2.839 / 2.960 | 1.815 / 2.815 / 4.781 |

Each connected run cycles through the following four rows 16 times.
The short input alternates `-480\n` and `120\n` as a minute-offset
probe. It does not exercise Home's settings parser. Each longer value
repeats the byte 32 plus the zero-based edit number. A replacement
group contains 108 fixed bytes, one 24-byte maximal parent and the
body. Group size excludes the key, framing, escapes and replies.

| Body B | Group B | Two-mini edits | Trigger to R p50 / p95 ms |
|---|---:|---:|---:|
| 5 or 4 | 137 or 136 | 32 | 41.945 / 209.935 |
| 32 | 164 | 32 | 41.372 / 137.915 |
| 64 | 196 | 32 | 41.802 / 58.694 |
| 96 | 228 | 32 | 41.190 / 48.102 |

Shared hosts, fixed order, no interleaving of control and connected
runs. Even echoes had long tails. With 32 observations per width and
a growing history, these percentiles establish no ordering by width.
The local control includes its own storage and scheduling costs.
Subtracting its medians would give a misleading estimate of network
cost.

## Setup and reproduction

Two M4 Pro minis, sender on Darwin 27.0.0 and receiver on Darwin
27.2.0, 16 KiB host pages. Virtualization.framework, Garden Linux 7.3.3,
4 KiB pages, four vCPUs, 2 GiB per VM, EL0, no nesting. Two host
relays joined the VMs' Unix peer sockets over one private-network TCP
connection with TCP_NODELAY. The control joined the same relays by
socket pair on the sending mini.

The measurement used [5d5b1aa54](https://github.com/playbit/garden/commit/5d5b1aa542811e5140e47defb971af8c0bb1988b)
with temporary G instrumentation. This was an early build of the
compact writer, before the installed startup type correction. Reproducing
the timing loop requires the test instrumentation described below
in addition to the regular paired suite.

1. On fresh 256 MiB disks use `tests.fs_project` with
   `fsids=project:0102030405060708090a0b0c0d0e0f10:100-199` and the
   ordinary `tests/fs-peer.py` pair at scope 1 to seed an empty peer.
   Clone each side's own seeded disk per run. Keep the initial handle
   to File 101 open on both sides and check it still reads `Celsius`
   after the last update.
2. Use a plain paired grant for File 101, range 1000–1099 and a fixed
   test author epoch on the disposable writer. After initial inventory
   construction and connection, replace set reconciliation with the echo
   loop and 64 sequential transfers, one edit in flight. Send the 40-byte
   serial and digest key, then use the ordinary offer and admission paths
   without a reverse key request. Wait for R before the next trigger.
3. Coordinate the clients and transports through a test owner operation
   and gates on test-only RECOVER requests with client ID 555. Use
   conditional replacement with request IDs (17, 500) through (17, 563).
   Both readers use the real `std.fs.wait` with the previous revision,
   require a different revision, compare all returned bytes and close
   the fresh handle.
   Check the edit numbers, sizes, client exits and transfer completion.

This measures an instrumented connected path with ordinary publication
and scoped reads. It excludes boot, onboarding, reconnect, concurrent
writers, signed membership, batching and gap repair. The fixed author
and test gates are specific to these disposable runs. This supplies no
production live transport or budget change.

## Interruption after the first read

In two further one-mini trials, the receiving relay forwarded the
first R and killed its VM. The sending relay killed its VM before
delivering R to the sender. All four disks passed `storeverify` before
and after a cold boot. The regular owner recovered request (17, 500)
as File 101, serial 3, on each disk. Lookup returned the same revision
as its receipt and the bytes were exactly `-480\n`.

The [earlier queued path](versioned-projects.md) lost a read-confirmed
edit on VM exit. Keep synchronous publication for a durable reply.
These two trials test loss of both VM processes at one point after
publication. Host caches and power survived. They establish neither
physical power-loss behavior nor recovery at every earlier interruption.
