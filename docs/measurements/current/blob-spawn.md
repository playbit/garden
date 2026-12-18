# A spawn in a program of 20 store blobs, of a cell that reads none / one; that cell's first read

0.45 / 0.50 ms and 158 µs, medians of ten loads in the quieter of two boots
each, where `main` took 1.65 / 1.76 ms and 81 µs: a cell maps a store blob at
its first use, where every cell mapped all of its program's at its start. A
program of 16 blobs of 16 MiB spawns 8 cells that read one each, where
`main`'s sixth ended in its start with `SYS_E_FULL`.

- [Dec 9, a store blob at its first use](../blob-first-use.md)
