# Memory to stage Garden's desktop from source, least `mem=` in MiB

`sys.garden.main` takes 944, with an import of `src/`. An installed Garden has
2,048. Just before the last change below it took 704, against
1,184 four days earlier.

- [Dec 31, source limits doubled](../source-limits-doubled.md): 704 → 944
- [Dec 27, Home without the compiler's source](../home-check-by-name.md): 1,248 → 1,184
- [Dec 27, stacks charged for their page tables](../stack-page-tables.md): 2,448 → 1,248
