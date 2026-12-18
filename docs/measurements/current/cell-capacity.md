# Capacity on a 2 GiB guest

Startup estimate of 1,767–1,782 waiting cells with empty pools. A slot's share
of memory, a half of what the machine holds at startup, 882–890 MiB, where an
eighth was 220. A tree of `tests/cells` is 883 cells at its share, where it
was 218; three trees 2,598 at once; twelve 5,262 and 5,265, three or four
trees at their shares and the rest at the machine's room, where twelve shares
of an eighth were 2,498 and 2,569. On 4 GiB a cell holds 1 GiB with no `ram=`
beside a tree of 1,863, where a share of 466 MiB refused it.

- [Dec 9, a share of a half](../share-a-half.md)
- [Dec 9, a share of memory alone](../share-memory-alone.md)
- [Dec 9, object table](../object-table-growth.md)
