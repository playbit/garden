# 2026-11-30, retained blob size, storage and memory

The filesystem step 6 fixture creates one `model.safetensors` using ordinary
2 MiB Garden file writes. Its U8 tensor contains a repeating nonzero pattern
and each window carries its own offset. The timestamps are fixed. An
independent Python generator hashes all payload bytes and the 64-byte
descriptor. The authenticated publisher and signed-out reader boot from
separate disks. The Go provider runs on the same Mac, over VZ NAT.
[Run the fixture](../../ap/README.md#run-the-retained-blob-provider)

One measured run per size on the [M5 Max Garden VM](README.md#november-2026-mac-setups),
with four vCPUs, 2 GiB RAM and EL0 cells. Disk figures are allocated bytes
from `st_blocks × 512`. A publisher restarts twice. Its VM and provider
columns report the largest lifetime peak across their processes. VM physical
footprint includes guest RAM and cache. Provider and runner use peak RSS.

| Payload | Publisher disk | Provider file | Reader disk | Publisher VM | Reader VM | Provider RSS | VM runner RSS |
|---|---:|---:|---:|---:|---:|---:|---:|
| 20 MiB | 24,428,544 | 20,975,616 | 24,358,912 | 267,502,552 | 271,270,848 | 21,413,888 | 42,713,088 |
| 513 MiB | 540,155,904 | 553,652,224 | 541,786,112 | 822,658,800 | 805,848,432 | 24,117,248 | 42,123,264 |
| 100 GiB | 107,470,675,968 | 107,374,809,088 | 107,470,200,832 | 2,162,642,496 | 2,163,822,144 | 25,313,280 | 42,336,256 |

The provider revoked the account after receiving 65,536 payload bytes in
the smaller runs and 4,295,032,832 bytes in the 100 GiB run. The restarted
publisher reopened its pending job and resumed from the provider's surviving
offset. A repeated PUT obtained the same receipt and inode. After
the publisher stopped and the provider restarted, the fresh reader fetched,
pinned and hashed the complete file.

| Payload | Payload SHA-256 | Blob ID at local seal, receipt and reader pin |
|---|---|---|
| 20 MiB | `5923911dda3eac9df2cbc017e5d0dbd964580c35c9fa1a0d7951db6ed3338e44` | `b3f7ea64c79234fbce5c084bee8ea2f4be8ab6d2747b5ef8ca7bbeb74c9193df` |
| 513 MiB | `65faa009f2e0821fc2c2f8243c6c7b37f410998d8d0d417de699474253451b69` | `9a9919d70770368b8ba632bd33827a693bf2e14befe2df21474c897aa2ab5df0` |
| 100 GiB | `6021f437403bea4ab39420790686ea3389a84b1bf771cc7db74181ffb09f6ae3` | `240809668e0faa878e373ffa2aa7ba1b35479bacc371dd5d19f9724f636a3440` |

The 100 GiB Garden run started on November 30 and finished on December 1.
The resumed PUT took 5 h 00 min 22 s through the durable receipt. Python
then verified every byte of the provider's file. After the provider restarted
again, the fresh reader took 6 h 08 min 23 s from setup with a signed-out profile
through fetch, local seal and verified pin. It checked the header, a read
spanning a 16 MiB extent boundary, reads spanning and beyond 4 GiB, and the
last 32 bytes. A subsequent unauthenticated PUT was denied.

A separate host-to-host run used the same 100 GiB tensor and descriptor.
The Go QUIC publisher authenticated to the provider on loopback and
disconnected after 4,295,032,832 bytes. A new provider listener reopened
the same directory and the publisher resumed from that offset. After a
second restart, an anonymous Go client received all 107,374,182,400 bytes,
verified END and matched the digest and ID in the 100 GiB row.
The host run took 1,773 seconds including verification.

The local ordinary-file test also wrote 3 GiB and 20 GiB files to one
32 GiB Garden disk. It checked both payloads byte for byte after reboot
and ran the offline store verifier after each boot. Each checkpoint dirtied
at most nine 2 MiB blocks. The two boots and offline checks took 308 seconds.

## Startup mapping and hello

Three alternating pairs booted the same `tests/hello.bin` and guest kernel
with a 16 GiB disk per image. The 100 GiB publisher was uploading in another
VM throughout. Each boot issued one million synchronous NOPs and one million
batched NOPs. The following numbers are nanoseconds per operation, in boot
order. All six cells exited with status 0.

| Image | Synchronous | Batched |
|---|---|---|
| Starting commit `2e05f537` | 108,942 / 56,961 / 72,268 | 62 / 163 / 53 |
| Geometry-sized store tables, `1f1973ca` | 120,973 / 67,982 / 91,999 | 48 / 54 / 51 |
