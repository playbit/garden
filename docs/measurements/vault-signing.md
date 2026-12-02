# 2026-12-02, the vault (step 1), a signature through the vault

The Garden AP client signed its login proofs in its own cell. The vault
now signs them, one request and one reply away. This entry puts the two
side by side, with the other vault operations, `tests/hello` before and
after, and what the change costs in static data.
[The vault](../vault.md) · [Benchmark](../../src/tests/vaultbench.g)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB. The Mac was shared with other
sessions' builds throughout.

## Signing and the other operations

`tests.vaultbench` spawns a cell that runs the vault's own client loop and
calls it over a Channel. Each figure is the median of 50 calls after one
that is not counted, with the least and the most, in three incognito boots.
The message is 96 bytes, about a login transcript.

| Operation | Boot 1 | Boot 2 | Boot 3 |
|---|---|---|---|
| Signature in the caller's cell, as before: two HMACs for the seed, then Ed25519 | 1,589 µs (1,480–1,665) | 1,492 µs (1,470–1,701) | 1,491 µs (1,476–1,711) |
| `sign` through the vault | 1,697 µs (1,610–1,854) | 1,642 µs (1,604–1,896) | 1,637 µs (1,610–1,884) |
| `derive` through the vault | 119 µs (107–182) | 136 µs (114–170) | 115 µs (107–192) |
| `get` of an absent name | 118 µs (82–198) | 101 µs (75–294) | 109 µs (79–228) |
| `put` of 528 bytes, one commit | 13,865 µs (7,759–20,053) | 12,978 µs (7,791–22,091) | 11,346 µs (7,769–20,095) |

A signature through the vault takes 0.11 to 0.15 ms longer than one made
in the caller's cell, 7 to 10 percent. That is the round trip, which the
`get` of an absent name shows by itself, and opening the sealed seed. The
vault no longer derives the seed at each signature, which the caller did.
A `put` is a synced commit, and each storing operation is one.

A whole headless enrollment against a relay on the same Mac took 17 ms
from the AP client's first vault request to the relay's admission, and 32
ms while a session was joined: one run each, with a temporary timer in the
AP client. Of the first, the `expand` and its commit were 7 ms, the QUIC
connection 5 ms and the signature's round trip 2 ms.

## `tests/hello`

Five pairs, main's image and this change's turn about, incognito, the same
`hello.bin` (the two builds' are byte for byte the same).

| Build | Synchronous NOP | Batched NOP |
|---|---|---|
| Main (ae11a82) | 26.953 µs median (23.496–30.258) | 32 ns median (31–38) |
| This change | 26.995 µs median (23.691–28.338) | 33 ns median (30–33) |

No change. The row in the README stays.

## Static data

`sv`'s static data is memory no cell gets. The vault port adds 8,256
bytes to it, 97,681,301 to 97,689,557: its 4 KiB output ring and one more
port's record. The startup estimate read 1,746 more cells on main's image
and 1,743 on this change's in one pair of boots, and 1,741 and 1,750 in a
later pair, the other way around.

A G cell's coroutine frames are static data too, 128 of the largest, and
count against its share of RAM. The vault's request and reply are records
of 1,456 and 1,040 bytes. Held in a suspending caller, they made every
call site cost several KiB a frame.

| Program | Static data on main | Records in callers' frames | Bytes on data stacks, as merged |
|---|---|---|---|
| `sys.ap` | 70,631,184 | 74,270,768 | 70,420,376 |
| `tests.blobtransfer` | 94,591,568 | 120,533,320 | 95,852,008 |
| `sys.home` | 131,121,600 | | 131,123,440 |
| `sys.vault` | none | | 3,129,936 |

With the records in frames, the blob transfer test's cell and its worker
no longer fit one share, and `sv` refused the worker's spawn. As merged
the AP client is 0.3 MiB smaller than before the vault, and the test's
cell takes the same 48 blocks.

## Data stacks

A G cell has 64 data stacks. A coroutine takes those of its deepest call
chain when it starts and keeps them until it ends, and a variable-size
value in a suspending function is one. With the requests as byte arrays
in the callers, every coroutine that reached the vault kept three to ten
more, and those that stay kept them for good. The counts are the stack
report's, `lang check src sys.ap.main`.

| Coroutine of `sys.ap` | Lives | On main | Byte arrays in the callers | As merged |
|---|---|---|---|---|
| `main` | The cell's run | 13 | 15 | 13 |
| `blobstreams` | The cell's run, with a file system | 9 | 11 | 9 |
| `forward` | The cell's run | 1 | 1 | 1 |
| `homes` | The cell's run, with Home | 2 | 11 | 2 |
| `unlock` | The cell's run | 2 | 12 | 3 |
| `homeaccount` | One Home's run | 2 | 11 | 5 |
| `prove` | One sign-in | 9 | 12 | 9 |
| `provision` | One profile record | | | 8 |
| `refresh` | One Home restart | | | 4 |
| Those that stay | | 29 | 61 | 33 |
| With each worker at once | | 38 | 73 | 54 |

At 61 a sign-in on a desktop with a file system found no stacks and the
cell ended. So did a sign-in after Home restarted without one, since the
old Home's `homeaccount` was canceled inside a `select`, which never
hears of it, and kept its 11. As merged, `std.vault` sends a request in
one function and takes the reply in another, on the same stack, and
returns a signature as a fixed array. The port reader and the Home
binder start a worker for what touches the vault, and the old Home's
`homeaccount` ends on a word from the binder, which waits for it. On
main it stayed behind too, with 2 stacks at each Home restart.
[Home restart harness](../../tools/sharing/test-home-restart.py)

## The profile tool

`profile.mjs` half-closed its socket and waited for the runner to close.
In 500 runs against one instance, 7 hung until the tool's 10 s timer.
Closing once the write has returned: 400 runs, none hung, the slowest 88
ms, median 77 ms, and the guest counted every record.

## Not measured

A Raspberry Pi 5. Home's own path from the key's last character to the
display name. The vault under more than one client.
