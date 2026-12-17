# 2026-12-17, G4, retaining a confirmed build

Run `gmake`, then `python3 tests/live-stage.py`. This sample used the
[usual Garden VM](README.md#the-usual-machine) on an M5 Max, macOS 27.2,
16 KiB host pages, Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB,
no nesting and a disposable 512 MiB store.

## Space

A, B and C differ in the root program. From the ordered executable
digests in A, subtract the ones in B or C. Look up the remaining sizes
after forced collection with the compiler grant absent. A verified
listing can show a program's code hash in place of its binary digest.

| Additional retained payload for A | Bytes |
|---|---:|
| Root executable | 113,444 |
| Key with B's exact binding | 33 |
| Unchanged v3 header | 1,280 |
| Total | 114,757 |

These are logical bytes in one run. KV, Space and device allocation
overhead are excluded. The public asset image and embedded runtime
were the same throughout. Changes to a large program such as Home
could retain much more. The earlier local experiment
used eleven manual pins in this configuration. The owner uses none.

## Recovery work

The owner reads and checks all eight executable images. With identical
inline regions, restoring A replaces 1,280 bytes in current. The existing
404,672-byte Bedrock and 163,696-byte C init remain in place. The
2 MiB block is the unit of preparation. The header size alone does
not measure physical writes. Counting an attempt and confirming A are
separate synchronous commits.

For the C image comparison, compile `apps/init.c` at `124cd49d` and
at this change with the same `_build/app.env` flags and cell objects.
The flat binary grew from 157,856 to 163,696 bytes. The latter matches
`_build/apps/init.bin` byte for byte. The separate G-only first cell
is 88,146 bytes, 492,818 including Bedrock. It declines an explicit
return. It continues to confirm and fall back using only the boot Space.
