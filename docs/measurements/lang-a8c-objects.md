# 2026-11-13, lang A8c, the rewrite of a persistent root's object of an earlier form

A persistent root that is an object of its own holds its schema since
A8c, and a start whose entry's schema hash is not the program's rewrites
the object into one of the program's form before any root is mapped
(docs/lang.md 3, "A type that changed"; docs/store.md, "A persistent
root's object"; `g_obj_rewrite` in the runtime lang/croot.c emits). The
usual machine (README.md): the Garden image under Virtualization.framework
with nested virtualization, our kernel with 4 KiB pages; `CNTFRQ_EL0` is
24 MHz.

## Method

`tests.chain` keeps `rec boots int, entries vec Entry`, each `Entry` a
`rec boot int, n int, prev opt link Entry` of 24 bytes, linked to the one
before. `tests.chainwide`, its later form, has a field `wide int` before
the entries and `weight int` at each entry's end, 32 bytes: every
element and where they begin move, and every link with them. Each run
of the image, copied to `_build/chain.bin`, on a store made fresh for it:
`tests.chain` twice, 200,000 entries committed, then `tests.chainwide`,
whose start rewrites the object and prints the time from the old
object's open to the end of the conversion, `cell_ticks` on either side;
the commit that names the new object follows with the start's other
work. Then `tests.chainwide` again, which reads the object in place.
Three runs in one sitting.

## The rewrite

| | 200,000 elements, 4.8 MB to 6.4 MB |
|---|---|
| the rewrite, the line's time | 60.3, 63.7, 63.7 ms |
| the whole run of that start, `sv`'s wall time | 100, 105, 105 ms |
| the next start, in place, the same run | 41, 41, 42 ms |

What to take from it:

- About 0.3 µs an element. The value is walked twice, once to measure
  what the new object needs and once to convert, an element a frame for
  the entry and one a field, its link's target found again by its path in
  each layout; the old object's three blocks are loaded at their first
  touch and the new one's four written. It is paid once: the next start
  reads the new object in place, as A8b's did.
- A start that finds an object of the program's own form does what A8b's
  did, the header's check now the schema's length and offset too; its
  run is the 41 ms above, all but a fraction of it the program's own walk
  of 200,000 links and its commit.
- The rewrite writes the whole new object before its commit, so an
  object larger than `sv`'s share of uncommitted writes for a program,
  256 blocks of 2 MiB (docs/m6.md), ends the cell at the rewrite. Not
  measured: a rewrite near that size.
