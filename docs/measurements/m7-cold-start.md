# 2026-11-14, M7 B3, the compositor's cold start: Metal compiles its fragment stage, once for each shader text and each path vzrun runs from

docs/m7.md 7, "The shaders". B2 saw the compositor's first frame composited in
229 to 270 ms and a client's load to its first frame in 311 ms on some runs,
against 13 to 16 ms for the first frame on others, and B3 the first present at
264 and 268 ms on first runs of a newly built `vzrun`, against 34 to 45 ms
(docs/measurements/m7-b3-numbers.md). Measured to find where those 230 ms go
and what makes a start cold.

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), Dawn
chromium/7895 package 3 on Metal, cloned store per boot, no window. Two forms
of
run: `./run.sh incognito=1 compositor=0 gpu=2
_build/apps/compositor.g.bin _build/tests/rects.bin
_build/apps/gpu.bin`, whose client starts with the compositor, and
`garden boot -n <name> offscreen=1 incognito=1 compositor=0 gateway=1
gpu=2 ...` with `tests/inputbench` loaded as a client at once or 3 s
later. The builds were [PR 179](https://playbit.garden/historical/pr179.md)'s head and main at ec2e8ba, with
instruments that are not in the tree:

- **Dawn's own timers.** `vzrun` gave Dawn's instance a
  `dawn::platform::Platform` (`DawnInstanceDescriptor::platform`) that
  printed Dawn's trace events of 0.2 ms or more and its histograms:
  Tint's translation, `newLibraryWithSource` and
  `newRenderPipelineStateWithDescriptor`, each timed by Dawn.
- **The MSL.** A hook on the Metal device's `newLibraryWithSource`
  wrote out the source Tint gave it, for the offline compiler.
- **The compositor's steps.** `gpu.start` printed the time of each
  step, each followed by a work-done round trip, so that the server had
  done it: what the server does is then on the step that asked for it.

A start was made cold by a statement added to the fragment stage's
WGSL that changes nothing drawn, `if (q.paint.y == <n>u) { discard; }`
for a kind that is never sent, a new `n` for each cold run, and the
image built again; the vertex stage's text stayed as it was.

## Where a cold start goes

Dawn's timers, the first frame waiting for the pipeline as a `run.sh`
line has it:

| | warm, 5 runs | the fragment stage's text new, 5 runs |
|---|---|---|
| the shader module: Tint parses the WGSL | 0.45 to 1.11 ms | 0.42 to 0.46 ms |
| Tint writes a stage's MSL | 0.2 to 0.6 ms | 0.2 to 0.6 ms |
| `newLibraryWithSource`, the vertex stage | 0.45 to 0.85 ms | 0.46 to 0.54 ms |
| `newLibraryWithSource`, the fragment stage | 17 to 29 µs | 198.8 to 210.8 ms |
| `newRenderPipelineStateWithDescriptor` | 0.58 to 1.02 ms | 17.3 to 22.5 ms |
| Dawn's `CreateRenderPipeline` in all | 1.67 to 2.70 ms | 217.2 to 230.8 ms |
| `compositor: frame 1 composited in`, in the runs whose steps were not timed | 11.2 to 13.9 ms, 9 runs | 213.2 to 223.2 ms, 3 runs |

The first run after the build, when neither stage's text had been
compiled from that path, had its first frame composited in 266.9 ms;
under `garden boot`, with both stages new, the vertex stage's library
took 31.5 ms and the fragment's 183.9, and `CreateRenderPipeline`
238.4 ms. Dawn makes the pipeline on the ring's thread, which serves
every stream; the first frame's commands queue behind it there.

The compositor's side, two runs warm and two cold, each step's time
with its work-done round trip:

| `gpu.start`, from its first line | warm | cold |
|---|---|---|
| the adapter, the stream's first exchange | 5.2 to 5.9 ms | 5.1 to 5.2 ms |
| the device | 1.1 to 1.4 ms | 1.0 ms |
| the shader module | 0.8 to 1.0 ms | 0.8 to 1.0 ms |
| the pipeline | 2.3 to 3.3 ms | 231.0 to 231.2 ms |
| two buffers, the target and its readback, the cursor's texture | 4.0 to 4.3 ms | 3.9 to 4.4 ms |
| all of it | 13.7 to 15.4 ms | 241.8 to 242.8 ms |

`gpu.start` begins 4.4 to 4.9 ms after the compositor's `main`. Its
first frame, the waits put into start, then took 15.3 to 17.0 ms,
warm or cold: 2.7 to 3.1 to make textures of `tests/rects`'s two
images, of 64 and 512 pixels a side, 5 to 6 to draw, and the rest the
readback; its second frame 4.3 to 4.8 ms, the later ones about 2.

Offline, `xcrun metal -c` of the MSL Tint wrote took 0.18 to 0.20 s
for the fragment stage at every run and 0.02 s for the vertex stage.
It is not what Tint adds: the fragment stage with Tint's volatile zero
taken out of its division by 255, and with its guarded integer
division made a plain one, took the same. A fragment stage of one
texture read and nothing else took 0.10 s, and one that reads no
texture 0.02 s. So most of the 200 ms is Metal's front end on a stage
that reads a texture, and no rewrite of the compositor's shader that
still reads its textures would save much of it.

## What makes a start cold

Metal keeps what it compiles under the user's cache directory (`getconf
DARWIN_USER_CACHE_DIR`): in `com.apple.metal/` for a program that is
not run as an app, which is `_build/vzrun` run through its link, and in
`garden.vzrun/com.apple.metal/` for `vzrun.app` launched as the app,
which `garden boot` does; each under a directory named for the
compiler. What is there is found again only from the same executable
path. `compositor: frame 1 composited in`, on a `run.sh` line:

| The run | first | second |
|---|---|---|
| the shader text new to every path: three texts whose fragment stage alone was new; the build's own text | 213.2 to 223.2 ms; 266.9 ms | 13.0 ms, of the build's own |
| `_build/vzrun` linked again, the shader text one it had run, two builds | 12.4 and 13.9 ms | 11.2 ms |
| the same binary copied to another directory, run from its path in its bundle | 201.8 ms | 12.2 ms |
| that copy run through a link outside its bundle, as `_build/vzrun` is | 207.6 ms | 12.3 ms |
| `_build/vzrun` after those | 12.4 ms | |

And under `garden boot`, a shader text that `_build/vzrun` had run a
moment before took 238.4 ms in `CreateRenderPipeline` at its first
boot; a text new to both took 255.0 ms at its first and 1.7 ms at its
second, and with the client loaded at once after the boot, the load's
first frame came 289.9 ms after the load at the first and 37.0 ms at
the second.

So a start is cold when its `vzrun` has not run the compositor's
shader text from its own path before: the first run after the shader's
WGSL changed, or after a Dawn whose Tint writes another MSL; the first
`garden boot` after `run.sh` had run it, and the other way round; and
the first run of each worktree's own `_build/vzrun`, which is how a
newly built `vzrun` was cold for B3. A `vzrun` linked again at the same
path is not cold. A restart of the Mac and an update of macOS were not
tried: the cache is on the disk, and an update brings a compiler of
another build, whose directory is another.

## What would cure it

- **Dawn's blob cache, kept in a space**, which docs/m7.md 7 named.
  Dawn's Metal backend keeps in it the MSL Tint writes and nothing of
  Metal's, 0.2 to 0.6 ms of the 230. It would not cure it.
- **Metal's binary archive** (`MTLBinaryArchive`) would keep the
  compiled pipeline where `vzrun` chooses and not by path. Dawn at
  chromium/7895 makes no use of one: it is a patch to Dawn and a new
  package.
- **The pipeline made before a client asks for a frame**: it is.
  `gpu.start` makes it before the compositor's loop and does not wait
  for it, and Dawn compiles it on the ring's thread while the
  compositor goes on. The first frame waits only when it is asked for
  within those 230 ms: on a `run.sh` line, whose clients start with the
  compositor; at a `garden load` right after the boot; and with a
  window, where the compositor presents its first frame at its first
  tick that says a drawable ([PR 188](https://playbit.garden/historical/pr188.md)), before any client.
- **The pipeline made asynchronously** (`createRenderPipelineAsync`,
  which Dawn's Metal backend makes on a thread of its own) would free
  the ring's thread for the 230 ms, and the compositor's first frame
  would still wait for its pipeline. While the ring's thread compiles
  every stream waits, and on a line with a compositor the compositor
  is the `gpu` cell's one client (docs/m7.md 4), so nothing else does
  yet.

None of these is built. A cold start is 230 ms more, once for each
shader text and each path, and B3's 34 to 45 ms is the warm one.

## Not measured

- A restart of the Mac, and an update of macOS.
- Whether the key is the path or the file at it: a copy is a new file
  at another path, and a binary linked again a new file at the same
  path, which was warm.
- A cold start in a window, which B3's first runs, 264 and 268 ms, are
  consistent with: its warm 34 to 45 ms and the 230.
