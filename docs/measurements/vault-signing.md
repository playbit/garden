# 2026-12-02, the vault (step 1), a signature through the vault

The Garden AP client signed its login proofs in its own cell. The vault
now signs them, one request and one reply away. This entry puts the two
side by side, with the other vault operations, `tests/hello` before and
after, and what the change costs in static data.
[The vault](../vault.md) · [Benchmark](../../src/tests/vault_bench.g)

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
| Signature in the caller's cell, as before: two HMACs for the seed, then Ed25519 | 1,717 µs (1,693–1,798) | 1,715 µs (1,698–1,739) | 1,723 µs (1,710–1,736) |
| `sign` through the vault | 1,683 µs (1,658–1,792) | 1,667 µs (1,647–1,691) | 1,668 µs (1,651–1,785) |
| `derive` through the vault | 131 µs (119–152) | 129 µs (117–157) | 130 µs (116–182) |
| `get` of an absent name | 102 µs (74–155) | 102 µs (73–166) | 97 µs (75–140) |
| `put` of 528 bytes, one commit | 9,048 µs (7,820–11,015) | 9,281 µs (8,720–11,846) | 9,153 µs (7,921–11,828) |

Signing through the vault costs one round trip, which the `get` of an
absent name shows by itself: 0.1 ms, about 6 percent of a signature. The
two HMACs the caller made for the seed at each signature take under 1 µs,
and the vault opens a sealed seed in their place.

The first two rows do not show that cost as their difference. The
signature is one function in both cells of the benchmark, and it runs
about 0.14 ms slower in the caller's cell here. In an earlier build of this
change, with another client in `std.vault`, the medians were 1,491 to
1,589 µs in the caller's cell and 1,637 to 1,697 µs through the vault:
there the caller's cell was the faster by 0.11 to 0.15 ms. Repeating
either loop after the others gave the same medians. Why one function's
time differs by cell and by build was not found.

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
the AP client is 0.2 MiB smaller than before the vault. The test's cell
is 1.2 MiB larger, and its worker starts.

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
