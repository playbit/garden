# 2026-11-10, M7 A1: Dawn in vzrun

docs/m7.md 2: `vzrun` links Dawn, a package of static libraries that
`deps/dawn/build.sh` builds apart and `make` fetches. The numbers are
the spike's (S2, branch `m7-s2-dawn-vzrun`, its commit message the full
write-up) and this change's, which agree. Apple M5 Max (Mac17,7), macOS
27.2, Apple clang 21.0.0, cmake 4.3.1, ninja 1.13.2; Dawn at
chromium/7895. Nothing here is on the cell-to-`sv` path.

| Measure | |
|---|---|
| the package built from nothing: clone, Dawn's fetch of its dependencies, compile | 135 s, 1.3 GB of sources |
| the same with the build tree there | 6 s |
| `libwebgpu_dawn.a`, `libdawn_wire.a` | 20.1 MB, 1.4 MB |
| the package, packed | 2,875,596 bytes |
| `vzrun` without Dawn, with it | 243,312 bytes, 10,184,032 |
| `make _build/vzrun` with the package present | 2.8 s |
| the same with the package fetched from blob.playbit.app first | 3.8 s |

`dawntest=metal`, before the VM starts: Dawn's wire server over a native
instance, driven through bytes by Dawn's own client. Three warm runs of
the spike and one of this change:

| Measure | The spike, three runs | This change |
|---|---|---|
| native instance and adapter, ms | 4.9 to 5.4 | 6.8 |
| adapter and device over the wire | 0.6 to 0.8 | 0.9 |
| WGSL compiled, compute pipeline made | 1.1 to 2.1 | 3.7 |
| two buffers made, 4 MiB written | 2.1 to 2.4 | 2.6 |
| compute pass, copy, 4 MiB mapped and read | 4.4 to 4.7 | 5.0 |
| the whole self-test | 14.1 to 16.1 | 20.5 |

- Every one of the million numbers came back squared. The job is
  4,196,200 bytes in 39 pieces, each a wire command or a chunk of one:
  the 4 MiB write is one command that Dawn cuts into five chunks, since
  it is larger than the 1 MiB the test's buffer allows. Without the
  data a command is 16 to 320 bytes.
- The first run ever took 107 ms, 96 of them in the last three rows:
  the system caches compiled Metal shaders, and a new shader pays that
  once.
- `dawntest=null`: every command taken and every answer back, 4.2 ms.
  The Null backend keeps no buffer contents, so no value is checked;
  what fails the test there is an error the device reports.
- After the review's fixes, with the server making no spontaneous
  callbacks so that everything runs on one thread: 16.9 ms on Metal and
  3.7 ms on the Null backend. Thirty runs of the two files under
  ThreadSanitizer: no report, where the reviewer had one in twenty
  before. A shader that does not compile: `self-test FAILED` on both
  backends, six device errors each.
- `apps/gpuring` with the hello's new field: `version 2, Dawn 7895`,
  ok. `apps/hello`: 31,559 ns per sync round trip, 34 ns batched, on a
  Mac busy with other sessions; `sv` and the cell runtime are untouched
  but for that field. `apps/compositor` with `apps/rects`: the frame's
  hash as before, a595d1d4f6dd2afa.
