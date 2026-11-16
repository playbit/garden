# 2026-11-15, a trim invalidates the TLB only where the stack had a table (PR 203): a trim by what the stack holds

`cell_stack_trim` unmaps a data stack above a byte in two passes: a scan
that clears the entries of the pages mapped and gives them back to the
pool, skipping every 2 MiB that has no level-3 table, and then the TLB's
invalidation by address. The second pass ran over every page from the
trim's top to the stack's high-water mark, mapped or not, one
`tlbi vaae1is` each. A stack is 2 GiB since this PR
(docs/measurements/stacks-2g.md), so a stack with a page at its base and
one at its end paid for 524,288 of them. With this change the second
pass skips the 2 MiB that had no table when the trim came, as the first
does (cell/stack.c, `cell_stack_trim`). The PR's independent review
found the cost.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. A test that is
not in the tree mapped pages of stack 0, timed `cell_stack_trim(0, 0)`
with `CNTVCT_EL0`, and did it three times in a boot; the head before the
change and the change, one boot each, one after the other.

| the stack held | before | after |
|---|---|---|
| two pages, its first and its last, 2 GiB apart | 61.5 to 62.0 ms | 118 to 131 µs |
| 32 pages, one in every 64 MiB of its 2 GiB | 59.7 to 60.0 ms | 1.85 to 1.90 ms |
| 16 MiB, every page of them | 469 to 536 µs | 471 to 540 µs |
| two pages side by side | 0 to 4 µs | 0 µs |

- A trim costs by the 2 MiB of the stack that held a page, 512
  invalidations each, about 58 µs, and no longer by the span.
- A stack filled page after page, which is what the language's values
  are, trims as before: `tests/stack`'s 4,096 pages and 8 tables in
  475 µs, and a stack of 2 GiB in 62 to 66 ms
  (docs/measurements/ram-511g.md).

## Not measured

- One invalidation of the whole TLB in place of many by address, for a
  trim of many pages: it would end the 62 ms of a full stack's trim too,
  at the price of every other entry the TLB held.
