# 2026-11-10, L1, namespaces and files: the one-app build of an app in the language

docs/source_plan.md L1: the language's source is a tree, `src/`, a
directory a namespace and a file one definition, and `lang build src
apps.hello.main` compiles the program a function reaches where `lang
build apps/hello.g` compiled a file and the prelude (docs/lang.md 2,
"Namespaces and files"). The compiler now reads the whole tree on every
run, 124 files in 18 directories and 41,233 bytes today, and `make` runs
it for every app in the language when any file of the tree changed,
replacing an app's C only when it came out different. Nothing in `sv`
or the cell runtime changed. Apple M5 Max, macOS 27.2, the Mac shared
with other sessions; `_build/lang` is the build's own, with ASan and
UBSan. Timed around the process by a Python loop, five runs each
(seven of the compiler alone), sorted; `main` is df31075 in a worktree
of its own beside this one, measured in the same minutes.

| Measure | main | L1 |
|---|---|---|
| `make _build/apps/hello.g.bin` after its source was touched: `lang`, the C compiler, the link, `objcopy` | 224 / 230 / 234 / 243 / 248 ms (208 to 255 ms in m6-step-5-one-app-build.md) | the same four steps after a definition was edited: 243 / 245 / 246 / 249 / 250 / 253 ms |
| the same, a file of the tree touched and the C the same: `lang` alone | does not exist: a touch is the row above | 103 / 104 / 107 / 107 / 107 ms |
| the same, nothing changed | | 12 to 14 ms: `make` and its three `find`s |
| `make _build/apps/clicker.g.bin`, 63 definitions | 356 / 359 / 363 / 374 / 380 ms | edited: 373 / 375 / 383 / 384 / 387 / 394 ms; touched: 111 / 113 / 114 / 116 / 123 ms |
| `lang build` alone, hello | 73 to 79 ms | 75 to 81 ms |
| `lang build` alone, clicker | 75 to 81 ms | 83 to 84 ms |
| `lang fmt src`, every file parsed, resolved and rendered | | 80 to 83 ms |
| `lang fmt` of one text, which reads no tree: what a start of the compiler costs | 70 to 77 ms | 76 to 77 ms |

A start of the compiler under the sanitizers is seventy of its eighty
milliseconds, so reading and parsing the tree is the three to eight on
top; the one-app build gained ten to twenty, the tree's read and the
stamp's `cmp`, `mv` and `touch`. An edit under `src/` runs `lang` for
all sixteen apps, since a file added anywhere between a name and the
root can change what the name means: that is sixteen of the 75 to 84 ms,
side by side under `make -j`.

The images against main's, from the whole build on each: fifteen of the
sixteen `.g.bin` are the same byte for byte, `clicker.g.bin` among them;
`fetch.g.bin` has the same size and differs in the numbers of its two
message types, which follow the order the program reaches them in.
Every app's transcript on the Garden image, one incognito boot each
(AGENTS.md 4's recipes), has main's lines but for the times: `hello.g`
31,421 ns per sync round trip and 34 ns per batched op (29,665 and 35 on
main the same hour; the image is the same file), and `clicker.g` beside
the compositor with `input=apps/clicker.input frames=250` its seventeen
lines word for word and frame 200 `dc8f576116b3719d`, the hash of
2026-11-09. The frame a scripted event lands in moves by one to three
from boot to boot of one image, on main as here (frame 100 was
`25ebcb11efb9e0ca` in three of main's four boots and `43f04d93e5f80ec1`
in the fourth, and two and two here), and `actors.g`'s three `sv` lines
about its workers' ends change order the same way; neither is the
change's.

A definition moved to another namespace and referred to by its new name
builds the same image: `ns` moved from `apps.hello` to a new
`apps.timing` and called as `timing.ns`, and `KIND_PRESENT` and `Frame`
moved from `apps.clicker` to a new root namespace `proto` and written
`proto.KIND_PRESENT` and `proto.Frame`; `hello.g.bin` and
`clicker.g.bin` came out the same byte for byte, and so did their C,
which names a definition by its bare name. The moves were undone.

`lang/test.sh`: 217 pass, the 169 of main and 48 in eight trees and three
texts for the rule, the two refusals, the two renderings and the files'
names.
