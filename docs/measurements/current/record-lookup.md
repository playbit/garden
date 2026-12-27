# Record lookup and a project's mount, M4 Pro, EL0

A lookup in a mounted archive of 64 to 1,024 records takes 5 µs, and reading
the first bytes of a record about 115 µs. A project with 500 saves opens in
286 ms at the median, 280–292 ms over nine cold starts, against 2,689 ms
when each lookup loaded the index again. The service that the native compiler
builds takes 1.86 s.

- [Dec 27, buffers of records with slices keep their pages](../held-stack-reuse.md)
- [Dec 26, lookups through the archive's own mapping](../record-lookup.md)
