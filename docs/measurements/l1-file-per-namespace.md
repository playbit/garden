# 2026-11-10, L1, a file per namespace: the compiler alone and the one-app build

docs/source.md 2 as changed: a file of `src/` is a namespace, its
comment and then its definitions in the order of their names, where it
was one definition. The tree is 17 files and 41,463 bytes,
`src/prelude.g` and sixteen under `src/apps/`, where it was 124 files in
18 directories. Nothing in `sv` or the cell runtime changed.
[M5 Max host](README.md#november-2026-mac-setups), shared. Both compilers used
the build flags with ASan and UBSan. Timed around the process by a Python
loop, sorted. The compiler alone: seven runs each, main's (9858464, on
its own tree) and this one's turn and turn about. The one-app build:
five or six runs, here only.

| Measure | main, a file per definition | a file per namespace |
|---|---|---|
| `lang build src apps.hello.main` alone | 60 / 60 / 62 / 64 / 65 / 66 / 67 ms | 59 / 59 / 59 / 60 / 60 / 63 / 70 ms |
| `lang build src apps.clicker.main` alone | 64 / 65 / 68 / 68 / 68 / 71 / 72 ms | 63 / 63 / 64 / 64 / 67 / 68 / 69 ms |
| `lang fmt src`: every file parsed, resolved and rendered, here sorted too | 60 / 62 / 62 / 62 / 63 / 63 / 65 ms | 59 / 59 / 59 / 60 / 60 / 62 / 64 ms |

| The one-app build, here | |
|---|---|
| `make _build/apps/hello.g.bin` after a definition was edited: `lang`, the C compiler, the link, `objcopy` | 222 / 222 / 224 / 224 / 225 / 225 ms |
| the same, its file touched and the C the same: `lang` alone | 88 / 89 / 91 / 91 / 108 ms |
| `make _build/apps/clicker.g.bin`, 63 definitions, edited | 348 / 348 / 349 / 349 / 352 / 353 ms |
| the same, touched | 92 / 92 / 93 / 93 / 96 ms |
| either, nothing changed | 16 to 18 ms |

Reading 17 files where there were 124 takes one to four milliseconds
off a run of the compiler by the medians, which is inside the spread of
either column: no slower, and not shown to be faster. The one-app build
was not measured on main in this sitting, so its rows are no before and
after; they are in the range docs/measurements/l1-one-app-build.md has
for a file per definition.

The C of all sixteen programs is main's compiler's on main's tree, byte
for byte (`lang build src apps.<name>.main`, both ways), so the images
are the same: a program is what its root reaches in the order reached,
and neither the order of a file's definitions nor a comment is in it.

Not measured: the whole build; the Pi.
