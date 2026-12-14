# 2026-12-14, prepared roots, scratch and verified pages

Host store model on an Apple M5 Max (Mac17,7), macOS 27.2 with
16 KiB pages, ASan and UBSan, no guest or nesting. Compared the direct
writer used by Bedrock and the [prepared writer](../persistent-memory.md#account-for-pages-and-publish)
in the same build based on `969a76d1`. These are operation counts.
Bedrock still holds its lock across the direct write.

## Space and work bounds

Host `sizeof` gave **5,152 bytes** for a single publisher, including
64 proposed roots of 80 bytes each. The store holds one pointer to
that plan. It reuses the decoded path, per-block scratch, reservations
and three volatile bitmaps. One flag in each existing release summary
identifies a bitmap page with outstanding proposals. No extra volume
bitmap or per-edit list of places.

One step inspects up to 64 summary bytes and processes at most one
4 KiB bitmap page (512 words), refunds up to six pairs of a path or
switches at most 64 roots. Cancellation only walks the summaries and
bitmap pages. With widely scattered edits the summary scan can span
the volume, 8,192 bytes at 1 TiB. Completing these operations still
takes multiple lock holds. No bound on elapsed lock time follows from
these counts.

## Verification

One run per method from the same seed (280) of
[`prepare_roots`](../../lib/test/ostore_test.c) on a 256 MiB model
device. Two relatives share a whole extent at block 17 and a sparse
leaf at 620. One replaces page zero, the other replaces pages zero
and one. Both discard 620. Start after staging the private leaves
and reserving the paths. Exclude the interleaved reader, unrelated
writer and flush so only the two replacements and two discards count.
Temporary counters measured host read calls, requested 4 KiB pages
including prefetch, and data pages hashed in the read path.

| Interval | Calls | Pages requested | Data pages verified |
|---|---:|---:|---:|
| Direct preflight | 8 | 1,040 | 1,024 |
| Direct adoption and path writes | 22 | 1,058 | 1,024 |
| Direct total | 30 | 2,098 | 2,048 |
| Preparation through decision | 18 | 1,054 | 1,024 |
| Apply and publish, five steps | 0 | 0 | 0 |

Preparation checks each private leaf against the path being built
and records reversible ownership changes while its decoded places
are available. This avoids the separate preflight and a second walk
to each base. Reads of relative nodes and old places remain fallible
until the decision. The model injected bad bytes starting at each
of the 18 read positions in turn. Raw device I/O errors still have
the embedder's fatal contract.

The [7b dense workload](streamed-replacements.md#reads-and-verification)
verified 90,112 data pages twice. The model shows why one pass can
suffice. The guest workload has yet to use the prepared writer.
