# 2026-12-14, Cell completion after grant release, hello and named restart

Compare main `8a053ffb` (A) with publication after capability release
(B). Use the [usual M5 Max Garden VM](README.md#the-usual-machine),
macOS 27.2, 16 KiB Mac pages, Linux 7.3.3 with 4 KiB pages, four vCPUs,
2,048 MiB and EL0 cells without nesting. Each row used a fresh incognito
boot per workload with the same kernel, runner and app binaries. Change
only the initramfs between builds.

Hello ran one million synchronous NOPs and one million batched NOPs
in groups of 1,000. The G program below started 100 children under
one name. Each child committed a counter to its table and exited with
the counter as its status. The parent timed the entire loop, including
the first start, and checked every result. Each run used one worker slot.

| Build | Sync ns per round trip | Batched ns per op | 100 named starts through await, µs |
|---|---:|---:|---:|
| A | 1,204 | 6 | 852,712 |
| B | 1,126 | 5 | 885,099 |
| B | 1,119 | 5 | 820,396 |
| A | 1,098 | 5 | 915,195 |
| B | 1,075 | 5 | 916,117 |
| A | 1,112 | 7 | 1,073,385 |
| A | 1,111 | 5 | 836,534 |
| B | 1,114 | 5 | 799,974 |
| **A median** | **1,111.5** | **5.5** | **883,953.5** |
| **B median** | **1,116.5** | **5** | **852,747.5** |

All 16 boots completed. The ranges overlap for each workload on the
shared Mac. The restart series includes commit and process startup costs.
It does not isolate the interval between grant release and observation.

```g
persist count int
fn worker = {
  count = count + 1
  commit count
  exit count
}
fn main = {
  let start = monotime ()
  for i in 1..101 {
    let child = try spawn cell worker "fred"
    assert try await child == i
  }
  print "release: " ((monotime () - start) / 1us) " us\n"
}
```
