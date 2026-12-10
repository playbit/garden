# 2026-12-10, local blob eviction, reusable store pages

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Garden ran Linux
7.3.3 on four vCPUs and 2 GiB of RAM in Virtualization.framework, with
EL0 cells and no nesting. The store page is 4,096 bytes. All page counts
come from `_build/storeverify` on stopped disposable disks.

Retiring a verified 2,097,169-byte public blob returned 520 pages
(2,129,920 bytes) to the local store. Its Blob ID was
`fb0136bfb9100a1c8321d574f85fb29406d7148e7195805d106c0b247b797d14`.
The same store also held a file descriptor for the same payload with
different content times, and a second, local-only public put. Both survived.
After reboot the dropped ID missed locally. A truncated HTTP/3 response
left a miss. Restoring the served bytes recovered the same ID and payload
with the publisher and AP stopped. On the final pressure image the drop
fixture also wrote and removed a damaged receipt tail to exercise read
availability. Across that run the stopped disk gained 519 net free pages
(2,125,824 bytes).

For pressure, A and B each contained 12 MiB + 17 bytes. The fixture fetched
A and then B, filled a 256 MiB disk until ordinary admission refused a write,
and stopped it. Each row started from its own copy with 1,758 pages free.
The first write read one byte of A at offset 13 before Source sent its
post-boot inventory. The other write cases pinned B and then A, releasing
the indicated pins before the write. The fetch case reopened the store without touching either candidate.

| Operation | Holds during admission | Victim | Free pages after operation | Net reusable bytes gained |
|---|---|---|---:|---:|
| Write and sync 1 MiB | Both released | B | 4,560 | 11,476,992 |
| Write and sync 1 MiB | B pinned | A | 4,560 | 11,476,992 |
| Write and sync 1 MiB | Both pinned | None, write returned `Full` | 1,758 | 0 |
| Write and sync 15 MiB | Both released | B then A | 4,056 | 9,412,608 |
| HTTP/3 fetch of 2,097,169 bytes | Both released, reboot tie | A | 4,311 | 10,457,088 |

One full transfer-suite run supplied the table. Each subsequent boot checked
the committed file or its absence and verified the surviving public payloads.
An earlier fixture with 2 MiB candidates exhausted both while a file close
still needed a larger changed-block reservation. The larger candidates make
one retirement sufficient for a 1 MiB write. The 15 MiB file required
both retirements and all 15,728,640 bytes verified on reopen.

The ordinary `tests/hello` image boot exited zero at the base, after the
single-blob change, and after the pressure change. One million synchronous
and one million batched NOPs measured 1,111/5, 1,168/6 and 1,114/5 ns per
operation respectively, one boot at each revision.
After review fixes, the single-blob and pressure revisions measured
1,418/7 and 1,441/7 ns per operation during concurrent fixture work.
The pressure image with the held-record scan continued across
batches, measured 1,119/5 ns per operation. After integrating verified
ranges and stream holds, the two images measured 1,578/8 and 1,530/7 ns
per operation during concurrent fixture runs. The final pressure head,
including nonzero-offset range use, measured 1,117/5 ns per operation.

[Run the eviction fixtures](../running.md#local-blob-cache-eviction)
