# 2026-12-09, a public blob put and read a piece at a time

`garden blob put` gathered a file whole in the source cell, which copied
it once more to hand it to `sys.fs`, and `garden blob read` took a whole
copy back. A put now goes a piece a request, at most a MiB, straight on
to the filesystem's draft, and a read comes back in ranges the reader
asks for. This entry times both, and a program that maps a large blob.
[Storing and reading](../file_system.md#blob-constants-in-g) · [Test](../../tests/resource-start.py)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, with
`driver_async_probe=virtio-pci` on the kernel line. The Mac was shared
with other sessions: its one-minute load average was 7 to 8.
`tests/hello` gave 1,164 ns a synchronous NOP and 5 ns batched.

## The workload

A boot runs the gateway, the source cell, `sys.fs` and init from the
build's own initramfs, on a fresh clone of the default 16 GiB store
image. Files of random bytes are put and read back with the build's own
`garden`, and the time is the command's, from its start to its exit, so
it includes the process and its connection, about 5 ms. A put's time
includes the host's read and hash of the file, and the filesystem's seal,
which hashes the draft. A read's time includes the host's hash of what it
read. A read went to `/dev/null`.

## A put and a read

Two runs each after the source cell rested, new bytes first, then the
same bytes again. A repeated put's seal hashes the kept copy too.

| Bytes | Put, new / again | Read | Before: put / read |
|---|---:|---:|---:|
| 1 MiB | 37 / 15 ms | 17 / 11 ms | 40 then 15, 16 ms / 11 ms |
| 6 MiB | 60 / 47 ms | 29 / 25 ms | 80 then 62, 60 ms / 35 ms |
| 64 MiB | 0.39 / 0.50 s | 0.21 / 0.16 s | refused: no room in the source cell |
| 1 GiB | 6.96 / 7.52 s | 2.84 / 2.54 s | refused |
| 5 GiB | 33.9 / 35.0 s | 13.2 / 12.5 s | refused |

By its 5 GiB a put moves 151 to 167 MiB a second, the seal included (a
first run on another boot took 30.6 s), and a read about 400. "Before" is
the build of `bef45ae1`, whose put and read are `main`'s, with its own
`garden`, three runs each earlier in the same sitting. The two builds were not alternated, so the small sizes say
only that nothing got slower.

A program that maps a 1 GiB blob constant started in 1.68 ms and read a
byte of each of its 512 blocks in 533 ms. One of 1,992,294,400 bytes
started in 1.68 ms and read its 950 blocks in 893 ms, on the 2,048 MiB
guest. Both had just been put.

## What a put holds

No cell holds a blob whole. The source cell keeps one Memory of a MiB for
the piece in flight, and `sys.fs` the 2 MiB window a file writer's `PUT`
already used. `sys.fs`'s binary went from 997,164 to 1,011,132 bytes.

While a 600 MiB put ran, a program with a blob constant from the store
started in 13 ms and one with a 5 MiB blob in 2.5 ms, a 5 MiB blob was
read back, and a second put was refused as busy. A put whose command was
killed held the draft for ten seconds, after which the next put was kept.

## Not measured

The port's own rate, which bounds a put, apart from what the cells do
with the bytes. The 33.5 GB model file. A store image larger than 16 GiB.
A put from the access point's fetch path, which shares the seal. The Pi.
