# 2026-12-12, per-Space pending blocks, pool cost and pressure

[Project §6, item 10](../project.md#6-milestones-after-m0) ·
[Design](../persistent-memory.md) · [Usual machine](README.md)

M5 Max, macOS 27.2 with 16 KiB pages, Virtualization.framework,
Garden Linux 7.3.3 with 4 KiB pages, EL0 without nesting. Four vCPUs,
2,048 MiB unless specified. Every headless boot used `incognito=1`
with a fresh 8 GiB volume on a sparse 1 TiB device. The Mac was shared.

The baseline was the integration of #222 and #223 at `3c825f7f`. The
comparison used the same kernel, runner and guest test binaries with
the changed supervisor. Boots alternated the saved baseline
initramfs and the changed one, baseline first in each pair. The final
build on the merged #223 (`dfc4147d`, including #221) produced the
same supervisor bytes as the comparison. All paired boots completed.

## What limits a writer

- In one boot per build, [dirty](../../tests/dirty.c) maps 600 blocks
  beside hello. Writing one byte per huge block without committing
  exhausts a slot after **256 bytes of payload** in 512 MiB of huge
  units. The store to block 257 ends the writer. The neighboring cell
  finishes. The share applies independently to small and huge units.
- With 8,192 MiB and four copies of [spacedirt](../../tests/spacedirt.c)
  sharing a store, one boot per build, the 1,025th pending block in
  one Space is refused. Naming the full Space and one more block in
  a second Space returns `SYS_E_FULL`. Both sets survive and commit
  separately. The 1,024-block transaction writes 1,024 data pages.
- [Pressure](../../tests/pressure.c) writes 205 blocks of two Spaces
  under snapshot and shadow pressure. Every run of both builds wrote
  205 data pages and 426 node pages (2,584,576 bytes together). It
  hashed 18 blocks without a shadow. [Evict](../../tests/evict.c)
  verifies 640 blocks with 512 huge units, committing in batches of
  64 to stay below the dirty limit. This measures clean eviction only.

## Bookkeeping

The minimum pool has 512 small and 512 huge units. From
[`tables_init`](../../bedrock/space.c), with 2,048 hash entries, 128 bytes
of free bits and rounding the mapping to 4 KiB, its promised table
falls from **76 KiB to 68 KiB**. Removing one 32-bit list position
and one 32-bit list entry saves eight bytes per unit before rounding.
The existing 256 bytes per capability object for discards now hold
the pending bits. The decoded nodes and the 16 KiB transaction array
are unchanged. `llvm-size` on the two supervisor binaries reported
341,618 and 341,082 bytes of text, respectively.

For a commit of one edited block, the old enumeration inspected every
dirty unit in the pool. With 200 unrelated dirty units this meant
201 entries. The new walk reads 32 bitmap words and looks up the one
set bit. These are operation counts from the code. The tradeoff for
a mostly idle pool is scanning 32 words even for one pending block.
The [store timer](../../bedrock/store.c) starts after enumeration and
reservation and ends before the durability flush. Its timings below
cannot quantify the removed scan and heapsort.

## Paired boots

Medians with minimum and maximum. Hello times one million synchronous
NOPs and one million batched NOPs, 1,000 per doorbell. Pressure reports
one transaction per boot. Its fault time is the mean under the lock per
boot. Evict times the first forward pass and the next forward pass after
reading backwards. The wide timing ranges give no basis for a speed claim.

| Quantity | Pairs | Before | Per-Space set |
|---|---:|---:|---:|
| Hello sync, ns/op | 5 | 1,430 (1,398–1,458) | 1,432 (1,396–1,498) |
| Hello batched, ns/op | 5 | 8 (7–8) | 7 (7–8) |
| Pressure first access, µs | 5 | 1,170 (930–1,532) | 1,263 (930–1,534) |
| Pressure store transaction, ms | 5 | 191.0 (77.5–387.1) | 214.3 (90.4–543.9) |
| Evict first pass, ms | 3 | 313 (307–315) | 287 (286–331) |
| Evict second forward pass, ms | 3 | 101 (85–207) | 77 (77–111) |
