# 2026-11-09, M6 step 5, the one-app build

`./build.sh apps/<name>.c` (or `.g`) builds that image through the full
build's own compile and link steps and nothing else, and `garden_build`
runs it for an agent (AGENTS.md 4, docs/m6.md 7). The usual machine
(Apple M5 Max, macOS 27.2), the Mac shared with other sessions' builds;
the kernel built. A build from a shell is timed around the process by a
Python loop, five runs; through the server from the request line to the
response line. `garden load` reads the image from `_build/apps/` on the
Mac (tools/garden/port.swift, `load`) and a boot on the share does the
same, so the one-app build is all a load or a reboot needs; only the
shipped form without a share reads the initramfs.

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

Landed on the branch after the listing and the exit, as 41e8eb8, with
the four files' conflicts resolved by hand (both texts kept): the
one-app build of `apps/counter.c` 144 to 148 ms and of `apps/hello.g`
232 to 236 ms from a shell, three runs each; `garden_build` of
`apps/tally.c` through the server 150 ms, then on an instance of its
own `garden_boot` up in 299 ms, `garden_load` of that image as a client
with its first frame 9.7 ms after, `garden_halt` in 106 ms; the server's
instructions name `garden_apps`, the language and `garden_build` in
that order. Headless runs: `apps/hello` 31,217 ns per sync round trip,
33 ns per batched op; `apps/clicker`'s script frame 200
`dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32
keys and "Hello Garden"; `apps/fault` its record; `garden test`'s three
refusals and a pong in 66 µs.
