# 2026-11-27, local blob seal and pin, bytes at the store device

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. The Garden guest
ran Linux 7.3.3 with 4 KiB pages, four CPUs and 2,048 MiB under
Virtualization.framework, EL0 cells, nesting disabled. The test disk
was a fresh sparse 256 MiB image.

Run `python3 tests/blobs.py`. For this measurement a temporary supervisor
counted `pages * SYS_PAGE_SIZE` in each successful `ostore_host_read` and
`ostore_host_write`. The guest console markers delimited each interval.
These counts include object-store metadata and flush writes. Host device
caching can affect physical I/O below this boundary.

| Operation | Payload bytes | Device bytes read | Device bytes written |
| --- | ---: | ---: | ---: |
| Stage and synchronously seal `abc` | 3 | 61,440 | 94,208 |
| Stage and synchronously seal the multi-block fixture | 2,097,169 | 0 | 2,199,552 |
| First pin and full read of `abc` after reboot | 3 | 24,576 | 0 |
| First pin and full read of the multi-block fixture after reboot | 2,097,169 | 4,390,912 | 0 |
| Pin and read the multi-block fixture immediately after seal | 2,097,169 | 4,235,264 | 0 |

Seal starts at the corresponding `seal begin` marker and ends at the first
fixture output after SYNC. Read intervals run from the corresponding
`read begin` to `read complete` markers. The first read of the small
fixture ran on boot three after the empty record was read. The first read
of the multi-block fixture ran on boot four after the small record was
read. Each interval includes the index lookup, whole-payload hash check
and a copy of every payload byte to the caller. Each reader keeps one
2 MiB snapshot block, so the two-block verification pass can reload
blocks when the range reads start again at byte zero.

With a separate 512 MiB disk containing 32 nonzero 2 MiB private records,
a temporary replicator marked the start and end of its normal discovery
scan. From the first scan's markers the same supervisor counted 139,264
bytes read and zero written. The next scan read and wrote zero. Both
scans excluded private spaces from inspection metadata, before mapping
their contents.

On two fresh 512 MiB disks, a C guest published the same one-byte record,
then committed zero or 32 unrelated plain-KV values of 800,000 bytes each.
A fresh boot read the byte by ID. The intervals from immediately before
the lookup to the returned byte were 28,672 and 4,210,688 bytes read
respectively, with zero bytes written. The reader maps whole 2 MiB blocks
on the index search path. Unrelated overflow value blocks stay unread.

The ordinary `tests/hello` NOP ring benchmark ran on the same Mac, first
with the supervisor before checked window preparation, then with the new
supervisor. Each boot issued one million synchronous and one million
batched NOPs. Synchronous round trips were 24.934 and 24.702 µs. Batched
operations were 31 and 29 ns. These are single-boot observations.
