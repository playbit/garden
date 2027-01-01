# 2026-12-31, what a file needs from the others, tokens

At `b5018cf48`, each of the 718 files of `src/` reads the same when the
bodies of every function and the values of every constant in all the other
files are gone. Declarations are 12 % of the tree's tokens as full forms.

| `src/`, binaries excluded | Tokens | Largest file | Bytes |
|---|---:|---:|---:|
| As written | 1,723,586 | 103,228 | 7,726,107 |
| As written, declarations only | 235,603 | 9,873 | 2,130,061 |
| Full forms | 2,452,458 | 156,514 | 9,555,855 |
| Full forms, declarations only | 301,326 | 15,998 | 2,292,651 |

A type is kept whole. Comments are in all four rows and make up 1,311,973
bytes of each.

| For each file, the other 717 keep | Files with the same full form |
|---|---:|
| Declarations with constant values, as written | 718 of 718 |
| Declarations, as written | 718 of 718 |
| The names of functions, types and constants whole, as written | 549 of 718 |
| The names of functions, types and constants whole, full forms | 718 of 718 |

The third row is the control. A call can leave out the constructor of an
argument, and its parameter's type says which one is meant. A full form
spells the constructor, so the fourth row needs no parameter types.

## What the graph stores

| | Count |
|---|---:|
| Definitions, with the prelude | 15,297 |
| Constructors of enums | 1,631 |
| Direct references between definitions | 81,596 |
| Of those, to another namespace | 48,131 |
| Bytes of all the records that hold them | 5,261,163 |

Half of the definitions have at most 26 others above them, counting callers
of callers. One in ten has 194 or more. The most is 1,924, above
`std.fs.Epoch`.

`src/` had 7,461 definitions on 2026-12-11, 11,878 on 12-25 and 15,227 on
12-31. That is about 560 a day in the last six days.

## Method

One deterministic count on the Mac host (M5 Max, macOS 27.2, 16 KiB pages).
No guest.

1. For each file, replace every other file with its declarations: each
   line that starts `fn` or `raw fn` keeps its head and gets the body `0`,
   and the lines under it go. Run `lang full src <file>` in that tree and
   compare every byte with the file's part of `lang full src src/` in the
   whole tree.
2. For full forms, first write each file's full form in its place.
3. Count tokens with `lex` of `lang/lex.h`, which adds the implicit
   semicolons and the end of each file.
4. Count definitions, constructors and references with `check_begin` and
   `resolve_all` of `lang/check.h`, each pair of definitions once. A record's
   size is its name, a count, a text hash, and a name and a hash for each
   reference. The size comes from that layout, and no store was read.
