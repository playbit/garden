# 2026-12-04, a whole read of a source tree, the compiler's name lookups

Every first read of a root in the source graph makes the unit's text,
parses it and resolves every definition, recording and sorting each
one's references (docs/source.md 4, "A tree is read whole"). A first
listing, `check`, `diff` and every write pay it. `show` after `hash`,
[a function's selection](source-function-click.md), pays its
resolution of every definition. Four commits make that cheaper without
changing what it gives:

1. **c1**, a namespace's child by name from an open-addressed table that
   `lang/tree.c` keeps with the namespaces, where `ns_child` scanned all
   of them. The resolver asks it once per enclosing namespace for every
   reference's short form.
2. **c2**, the lexer's keywords in rows of nine bytes, so that a row whose
   first byte or length differs from the word's is passed over at once.
3. **c3**, references and group members ordered by their names' words
   (`def_order`), where the sort formatted both full names with
   `snprintf` on every comparison.
4. **c4**, the builtins' names and the type words ruled out by their first
   byte before `strlen` counts them.

The baseline, **c0**, is main at `b8149484`. `src/` is Garden's own at
that commit, its 319 tracked files, 316 of them `.g` and 2.1 MB, in 316
namespaces, imported from a copy. The build's generated binary leaves
under `src/c/` were left out, as in
[a function's selection](source-function-click.md), which seeded 318
files.

## The read on the host

The [M5 Max host](README.md#november-2026-mac-setups), `lang graph` on a
store that held the import, built as `_build/lang` is: `-O1`, UBSan
trapping. A temporary loop ran each operation 20 times in one process,
dropping the kept tree before each, and temporary clocks timed the steps
of the read. Three passes alternated the five builds, forward, backward
and forward. The tables give the median of the three passes' means. The
Mac's one-minute load was 4.8 to 6.4.

`list main` is a whole read and a listing of the root:

| Step, ms | c0 | c1 | c2 | c3 | c4 |
|---|---:|---:|---:|---:|---:|
| Load the model from the store | 6.0 | 6.0 | 6.0 | 5.9 | 5.7 |
| Make the unit's text, lexing every file | 18.4 | 18.6 | 11.7 | 11.9 | 11.6 |
| Parse it | 9.6 | 9.7 | 9.6 | 9.6 | 9.5 |
| Match the unit to the model, begin the checker | 0.6 | 0.7 | 0.6 | 0.6 | 0.6 |
| Resolve every definition, recording its references | 71.4 | 28.5 | 29.4 | 27.9 | 20.2 |
| Sort the references | 17.9 | 18.0 | 17.9 | 2.0 | 1.9 |
| Hash every definition again | 21.1 | 21.1 | 21.1 | 21.1 | 20.5 |
| **The whole operation** | **144.6** | **101.7** | **96.5** | **79.1** | **70.3** |
| Range of the three passes | 144–148 | 101–128 | 96–116 | 78–99 | 70–93 |

Home's order for a function's selection, in the same loop: a round drops
the kept tree, lists the root, then asks `find`, `hash` and `show` of
`digit`. `hash` makes the unit and the checker again from the kept
model; `show` after it makes them again and resolves every definition,
without recording the references.

| Request, ms | c0 | c1 | c2 | c3 | c4 |
|---|---:|---:|---:|---:|---:|
| `list main`, the read | 149.6 | 101.7 | 96.8 | 78.8 | 71.7 |
| `find digit` | 14.0 | 13.8 | 14.0 | 13.6 | 11.8 |
| `hash digit` | 29.2 | 29.4 | 22.5 | 21.8 | 22.2 |
| `show digit` | 101.3 | 56.0 | 50.9 | 49.1 | 41.8 |
| **The selection, the sum of the three** | **144.5** | **99.2** | **87.4** | **84.5** | **75.8** |

The read in this loop follows the round before's `show`, where in the
first table each read follows another read. On c0 it took 5 ms more.

What is left of a read after c4 is spread out. In `sample`'s profile of
ten seconds of repeated reads, the lexer had 15% of the samples and no
other function more than 6%: SHA-256, the definitions' hash table,
copying and the renderer of the stored form came next.

The five builds gave the same bytes, status included, for `show`,
`hash`, `list` of the root and of `std.ui`, `find`, `check`, `diff` and
an error, and the same files for `export --source`, which renders every
definition in its short form. `def_order` and the `strcmp` of the two
formatted names agreed on all 28,302,400 ordered pairs of the tree's
5,320 definitions and variants.

### The lexer alone

A temporary harness lexed the 316 `.g` files 30 times. The best round,
the same in three runs within 0.2 ms:

| Build | c0 | c2 |
|---|---:|---:|
| Host flags, `-O1`, UBSan trapping | 12.9 ms | 8.8 ms |
| The cell's flags, `-O2 -fno-builtin` | 10.0 ms | 7.8 ms |

The tokens were the same, for `src/` and for every file under
`lang/test`.

## The source cell on the Mac VM

The [M5 Max Garden VM](README.md#november-2026-mac-setups) with EL0
cells, offscreen. The gateway and the source cell ran on an `incognito=1`
clone of a store into which a boot had imported the copy of `src/`. Only
`apps/source.bin` differed between the two builds, c0 and c4. Three
boots of each, alternating, five rounds in each boot. Each request is a
`garden src` command on the Mac, timed around the process. A round
starts with `sessions`, which drops the kept tree. The one-minute load
was about 6.

| Request, median (range) of fifteen | c0 | c4 |
|---|---:|---:|
| `sessions`, a request that reads no tree | 6.8 ms (6.0–10.6) | 7.3 ms (6.6–10.2) |
| `list main`, the first read of the root | 115.9 ms (114.8–129.3) | 64.9 ms (63.4–66.3) |
| `list main std`, the kept root | 9.7 ms (8.0–10.9) | 9.5 ms (6.8–10.4) |
| `hash main digit`, from the kept model | 27.8 ms (26.0–29.9) | 24.6 ms (23.5–25.0) |

Less the request that reads nothing, the source cell's first read of a
root went from 109 ms to 58 ms. Both builds gave `digit` the same hash.

## Home: a function's selection

The same VM, Home, the gateway, the source cell and the gpu cell,
offscreen, each boot on an `incognito=1` clone of the same store. Eight
boots alternated c0 and c4: c0, c4, c4, c0, twice. The one-minute load
was 5.5 to 7.7.

Each boot waited for Home's rows of the root, then four seconds for
Home's own start requests, then made the clicks below a second apart. A
click's time runs from the start of its `garden input` to the end of
the first `garden tree` that shows what it asked for: for a namespace,
rows in the column to its right that differ from those before; for
`digit`, the prelude's function, the whole page, with its text from
`show`, the Program row from `hash` and a referrer from `find`. The
polling interval is the resolution. A `garden tree` took 9 to 16 ms on
average during a namespace's click, and 25 to 49 ms during `digit`'s,
while the source cell worked.

| Click, median (range) of four | c0 | c4 |
|---|---:|---:|
| `std`, a first visit | 82 ms (78–88) | 81 ms (74–87) |
| `sys`, a first visit | 68 ms (62–75) | 70 ms (53–76) |
| `std` again, a row Home has | 51 ms (43–57) | 54 ms (43–55) |
| `digit`, a function, until its page is whole | 194 ms (180–207) | 147 ms (144–154) |
| `tests`, a first visit after `digit` | 80 ms (79–83) | 70 ms (58–76) |

The namespaces come from the kept tree in both builds and are the same
within the spread. A function's selection, whose `show` resolves every
definition, took 47 ms less, 24%.

The browser tab of playbit/garden#1 was not measured.
