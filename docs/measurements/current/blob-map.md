# One 36 MB blob pinned, mapped whole and 256 KiB of it read, first cell / a second cell

6.03 ms / 0.98 ms, medians of five boots (5.11–6.66 / 0.83–1.23 ms), where
`main` took 84.9 / 74.2 ms in the same sitting. `sys.fs` is charged no memory
for a mapping, where it held 36 MiB for each, and an object only while its
reply waits to be taken: the mapping cell's slot pays an object's entry, 430
bytes of its share of memory, for the body and one for each 16 MiB extent, 4
here. The block pool holds 2 MiB for each block read, 4 MiB here, shared by
both cells.

- [Dec 8, whole-body map](../blob-map.md)
- [Dec 9, Space charges](../sv-space-charge.md)
