# Record lookup and a project's mount, EL0

A lookup in a program's default store takes 5 µs on an M5 Max, and 17–22 µs
after a start once one lookup found a record. Those before it take 4 ms each. The first bytes of a record take about 0.1 ms.

These are of an M4 Pro. A lookup in a mounted archive of 64 to 1,024 records
takes 5 µs, and reading the first bytes of a record about 115 µs. A project
with 500 saves opens in 194 ms at the median, 190–205 ms over nine cold
starts, against 2,689 ms when each lookup loaded the index again. The service
that the native compiler builds takes 348 ms, 340–355 ms, from 2,029 ms.

- [Dec 31, lookups in a program's default store](../default-store-lookup.md)
- [Dec 27, copies of buffers whose elements keep slices](../native-slice-copies.md)
- [Dec 27, where the native service's time went](../native-project-open.md)
- [Dec 27, buffers of records with slices keep their pages](../held-stack-reuse.md)
- [Dec 26, lookups through the archive's own mapping](../record-lookup.md)
