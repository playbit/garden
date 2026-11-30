# 2026-11-09, M6 step 5, the one-app build

[M5 Max host](README.md#november-2026-mac-setups), shared with other builds,
kernel already built. Timed five shell runs around the
`./build.sh apps/<name>.c` (or `.g`) process in Python. For `garden_build`,
timed request line to response line. Both built one app through the full
build's compile and link steps. Loads and share-backed reboots read
`_build/apps/`; the packaged boot reads the initramfs.

| Measure | Result |
|---|---|
| `./build.sh`, the whole build, the kernel present, nothing Swift to rebuild | 37.8 s (user 18.0, sys 17.8): the language's 148 tests, the store's, the formatter, the runtime, 45 images, `sv`, the initramfs; 41.2 s with `garden`'s `swiftc` in it, 43.7 s with `vzrun`'s too |
| `./build.sh apps/hello.c` | 134 to 158 ms: the check that nothing under `cell/` or `lib/` is newer than the first runtime object, the compile, the link, `nm` and `objcopy` |
| `./build.sh apps/hello.g` | 208 to 255 ms: `lang build` first, after the same check on `lang/` against `_build/lang` |
| `./build.sh apps/clicker.c` | 147 to 177 ms |
| the images against the full build's | `hello.bin` and `hello.g.bin` the same byte for byte (md5) |
| `garden_build` of `apps/clicker.c` through the server, the child's end from `Process.waitUntilExit` | 223 to 231 ms, the same run from a shell beside it 158 to 177 ms: the script's output was at EOF 160 ms after the spawn and `waitUntilExit` returned 65 ms after that |
| the same, the end from `terminationHandler` | 147 to 152 ms, the shell's 148 to 151 ms beside it; the handler fired 19 to 25 µs after EOF. That is the server's way: `apps/hello.c` through the server as built, 143 to 145 ms, the shell's 143 to 146 |
| `garden_build` of `apps/hello.c` and `apps/hello.g`, before the change | 210 to 215 ms; 302 to 334 ms |
| a source with three errors, `apps/zz_broken.c`, untracked | `isError` in 127 ms; the text `build.sh apps/zz_broken.c exited 1:`, then clang's three errors with their carets |
| refusals | `apps/nosuch.c` "no such file" in 76 ms; `sv/main.c` "not apps/<name>.c or apps/<name>.g" in 86 ms; no `app` is invalid params in 0.1 ms; two sources the usage line; `cell/sys.h` touched: "changed after _build/obj/cell/font.o was built: run ./build.sh"; `lang/call.c` touched: the same for `apps/hello.g`, while `apps/hello.c` builds; the first runtime object missing: "no _build/obj/cell/font.o: run ./build.sh first"; another one missing is clang's own "no such file" |
| acceptance 7 with the build in it, offscreen and incognito | `garden_boot` up in 386 ms, the pong in 200 µs; `garden_build` of `apps/clicker.c` 226 ms; `garden_load` of its image as a client: DONE in 5.0 ms, its first frame 9.7 ms after; `garden_cells` the three cells in 0.8 ms; `garden_halt` in 111 ms |
| headless runs | `apps/clicker` from the one-app build, then the script: frame 200 `dc8f576116b3719d`, 14 pointer and 2 key messages, on: 16; `apps/hello` 30,522 ns per sync round trip, 32 ns per batched op (nothing in `sv` or the cell runtime changed) |

At 41e8eb8, three shell runs each took 144 to 148 ms for `apps/counter.c` and
232 to 236 ms for `apps/hello.g`. Through the server, `garden_build` took 150
ms for `apps/tally.c`. On a dedicated instance, boot took 299 ms, first frame
followed load by 9.7 ms, and halt took 106 ms. Headless checks gave 31,217 ns
per sync round trip and 33 ns per batched op in `apps/hello`, Clicker frame 200
`dc8f576116b3719d`, Rects `a595d1d4f6dd2afa`, Typer's 32 keys and “Hello
Garden”, a fault record, three expected refusals and a pong in 66 µs.
