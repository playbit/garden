# A blob constant mapped and read through, its extents opened at their first touch: 600 MiB / 1.9 GiB / 5 GiB on a 2 GiB guest

A first pass over every block 403–419 ms / 972–1,064 ms / 2.63–2.73 s, as
`main` for the first two, which does not map the third. A second pass 41–48 µs
/ 910–994 ms / 2.55–2.66 s: past the 64 extents a cell keeps open, 1 GiB, a
closed extent's blocks are loaded again, a fifth slower than `main` at 1.9 GiB
and 2.5 times on reads far apart. A start 1.6–4.3 ms whatever the size.

- [Dec 9, extents at their first touch](../blob-lazy-extents.md)
