# Record lookup and a project's mount, M4 Pro, EL0

A lookup in a mounted archive of 64 to 1,024 records takes 5 µs, and reading
the first bytes of a record about 115 µs. A project with 500 saves opens in
325 ms at the median, 308–344 ms over nine cold starts, against 2,689 ms
when each lookup loaded the index again. Since data stacks belong to live
values it takes 4.1–4.4 s, and not for its lookups.
[2026-12-26, lookups through the archive's own mapping](../record-lookup.md)
