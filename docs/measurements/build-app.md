# 2026-11-11, tools/build-app.sh: one app built by the script against make's goal for one image

One app's image is built by `tools/build-app.sh`, which runs the
compilers, the link and `llvm-objcopy` itself with what the whole build
wrote into `_build/app.env`, where it was a goal of `make`,
`make _build/apps/<name>.bin`, which the `Makefile` now refuses.
Nothing in `sv`, the cell runtime, the compiler or a cell changed, and
every image is the same bytes. The Mac of the usual machine, Apple M5
Max, macOS 27.2, shared with other sessions; nothing was booted, so
there is no kernel of ours, no guest and no nesting in these numbers:
every one is a process on macOS, whose pages are 16 KiB. Homebrew LLVM
23.1.5, GNU make 4.4.1, `_build/lang` built by Apple clang 21.0.0 with
ASan and UBSan. Timed around the process by a Python loop, seven runs
each, the two turn and turn about, sorted; the load average 2.8 at the
start and 2.7 at the end. "make" is `gmake --no-print-directory
_build/apps/<name>.bin` by this change's `Makefile` before it refused
the goal, whose rules for an image are main's (f3915bf); "the script" is
`tools/build-app.sh` with the app.

| Measure | make's goal | the script |
|---|---|---|
| `apps/hello.c`, touched: the C compiler, the link, `objcopy` | 142 / 143 / 144 / 144 / 144 / 145 / 147 ms | 129 / 132 / 133 / 134 / 135 / 138 / 139 ms |
| `apps/clicker.c`, touched | 152 / 154 / 154 / 155 / 155 / 155 / 155 ms | 140 / 144 / 145 / 146 / 146 / 147 / 147 ms |
| `apps.hello.main`, a text of `src/apps/hello.g` edited: `lang`, the C compiler, the link, `objcopy` | 161 / 162 / 163 / 163 / 165 / 168 / 168 ms | 143 / 143 / 144 / 144 / 145 / 145 / 148 ms |
| `apps.hello.main`, its file touched and the C the same | 44 / 44 / 44 / 44 / 45 / 49 / 178 ms: `lang` alone | 145 / 151 / 152 / 153 / 154 / 155 / 155 ms: all four steps |
| `apps.clicker.main`, 63 definitions, a text edited | 288 / 296 / 298 / 299 / 300 / 302 / 305 ms | 263 / 274 / 274 / 275 / 277 / 278 / 278 ms |
| `apps.clicker.main`, touched and the C the same | 43 / 43 / 43 / 44 / 44 / 44 / 44 ms: `lang` alone | 260 / 261 / 262 / 262 / 262 / 265 / 266 ms: all four steps |

The script is ten to twenty-five milliseconds under `make` wherever
both do the same steps. The cause was not timed apart; `make` reads the
`Makefile`, with its two `find`s and a `grep` over the tree, and every
object's list of headers before it runs a step, and the script one
`find` over `cell/`, `lib/` and `lang/`. Where they differ is a program
whose C came out the same, after an edit of another app's file or of a
comment: `make` keeps the last C and stops after `lang`, and the script
keeps nothing between runs, so it compiles and links again, 110 ms more
for `apps.hello` and 220 for `apps.clicker`. That is the price of a
build with no state, which several can run at once.

`garden_build` through `_build/garden mcp`, the time it reports, one
server and three calls each: `apps/hello.c` 118 / 122 / 135 ms,
`apps.hello.main` 140 / 141 / 142 ms; `apps.clicker.main` 260 ms and
`apps/clicker.c` 130 ms, one call each. The two largest C apps by the
script, one run each, to `time`'s hundredth of a second: `apps/init.c`
0.34 s, `apps/compositor.c` 0.30 s.

Every image the script wrote, 73 of them, each app in C and each
program, is byte for byte the one `make` wrote on main before the
change (`diff -r` of `_build/apps` against a copy).

Not measured: the whole build, which gained one rule that writes a
file; a Mac nobody else is using; the Pi.
