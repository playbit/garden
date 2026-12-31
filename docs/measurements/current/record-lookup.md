# Record lookup and a project's mount, EL0

A lookup in a program's default store takes 5 µs on an M5 Max, and 17–22 µs
after a start once one lookup found a record. Those before it take 4 ms each. The first bytes of a record take about 0.1 ms.

These are of an M4 Pro. A lookup in a mounted archive of 64 to 1,024 records
takes 5 µs, and reading the first bytes of a record about 115 µs. A project
with 500 saves opens in 348 ms at the median, 340–355 ms over nine cold
starts, from 2,029 ms. The same service through C took 194 ms. On an M5 Max
the two take 250 and 147 ms.

- [Dec 31, lookups in a program's default store](../default-store-lookup.md)
- [Dec 29, both services on an M5 Max](../native-image-build.md)
- [Dec 27, copies of buffers whose elements keep slices](../native-slice-copies.md)
- [Dec 27, where the native service's time went](../native-project-open.md)
- [Dec 27, buffers of records with slices keep their pages](../held-stack-reuse.md)
- [Dec 26, lookups through the archive's own mapping](../record-lookup.md)
