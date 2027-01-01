# Building a stored program by its name, M5 Max Garden VM

An edited draft of Hello took a median 1,338 ms, Sketch 1,717 ms and Home
4,938 ms on a loaded Mac. A build already in the cache took 486 to 563 ms, since
Source first reads the whole tree, 31,454 objects. It then held 290 MiB, and
[410 since the limits doubled](../source-limits-doubled.md). Reading
only the named program took 23, 372 and 3,760 ms in a prototype that is not
shipped. [2026-12-31, reading a stored program by its name](../stored-names.md)
