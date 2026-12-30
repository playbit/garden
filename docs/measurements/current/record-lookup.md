# Record lookup and a project's mount, M4 Pro, EL0

A lookup in a mounted archive of 64 to 1,024 records takes 5 µs, and reading
the first bytes of a record about 115 µs. A project with 500 saves opens in
348 ms at the median, 340–355 ms over nine cold starts. The same service
through C took 194 ms. On an M5 Max the two take 250 and 147 ms.

- [Dec 29, both services on an M5 Max](../native-image-build.md)
- [Dec 27, copies of buffers whose elements keep slices](../native-slice-copies.md)
- [Dec 27, where the native service's time went](../native-project-open.md)
- [Dec 27, buffers of records with slices keep their pages](../held-stack-reuse.md)
- [Dec 26, lookups through the archive's own mapping](../record-lookup.md)
