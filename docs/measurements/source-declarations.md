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
| Definitions | 15,277 |
| Constructors of enums | 3,885 |
| Direct references between definitions | 76,480 |
| Of those, to another file | 43,070 |
| Bytes of all the records that hold them | 5,042,773 |

Half of the definitions have at most 25 others above them, counting callers
of callers. One in ten has 179 or more. The most in a sample of 1,500 was
1,664, above `std.fs.Digest`.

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
4. Count references in the full forms. A record's size is its name, two
   counts, a text hash, and a name and a hash for each reference. The size
   comes from that layout, and no store was read.
