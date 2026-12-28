# Record lookup and a project's mount, M4 Pro, EL0

A lookup in a mounted archive of 64 to 1,024 records takes 5 µs, and reading
the first bytes of a record about 115 µs. A project with 500 saves opens in
186 ms at the median, 184–193 ms over nine cold starts, against 2,689 ms
when each lookup loaded the index again. The service that the native compiler
builds takes 321 ms, 310–331 ms, from 2,029 ms.

- [Dec 27, copies of buffers whose elements keep slices](../native-slice-copies.md)
- [Dec 27, where the native service's time went](../native-project-open.md)
- [Dec 27, buffers of records with slices keep their pages](../held-stack-reuse.md)
- [Dec 26, lookups through the archive's own mapping](../record-lookup.md)
