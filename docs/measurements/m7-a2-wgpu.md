# 2026-11-12, M7 A2: wgpu, a client of Dawn's wire in the app language

docs/m7.md 8, acceptance 5, as far as step A2 goes: an empty submit's
round trip to its work-done answer, timed in a client in the language
and in the `gpu` cell; a 16 MiB buffer write and a 16 MiB map read; and
what the choice to sleep and not spin costs. Nothing here is on the
cell-to-`sv` path. Apple M5 Max (Mac17,7), macOS 27.2, the Garden image
(Linux 7.3.3) under Virtualization.framework with nested
virtualization, 4 KiB host pages, 4 CPUs, 2048 MiB, Dawn at
chromium/7895 on Metal, every boot on a clone of the store. The Mac was
not idle.

`./run.sh incognito=1 gpu=0 _build/apps/gpu.bin
_build/apps/wgpubench.g.bin`. `apps.wgpubench` (src/apps/wgpubench.g)
asks for an adapter, a device and the queue, then:
- Submits a command buffer with no command and waits for the queue's
  work-done answer, 1,000 times back to back, and again 1,000 times
  with 200 µs between. 200 µs is longer than the 50 µs the `gpu` cell
  and `vzrun` spin before they sleep (`GPU_SPIN_NS`).
- Writes 16 MiB into a buffer and waits for the write's work done.
- Copies that buffer into one mapped for reading, waits for the copy,
  and times the map alone.

The writes and the reads go three times each, and every byte read is
checked. The `gpu` cell's line at the stream's end gives the time from a
client's frame going onto the ring, with none of `vzrun`'s for the
stream since, to `vzrun`'s next frame for that stream, whatever it is:
its mean is over every such pair of the run. That is 2,010 empty
submits, ten of them before the timing, and 14 more: the stream's
opening, the adapter, the device, the three writes, each timed from the
first of its 17 frames to its work done, the three copies and maps, and
the last work done. It includes the `gpu` cell's own hop onto the ring
and off it, and any wait for room in the client's queue.

The client in the language cannot spin: it has no index in shared
memory to spin on, and learns of a frame from a note (docs/m7.md
decision 23). So the choice that matters is `vzrun`'s, which while Dawn
has work under way spins 50 µs, then sleeps in `poll` for at most a
millisecond before it looks at Dawn's events again (docs/m7.md 6,
`LOOK_MS` in tools/vzrun/gpuring.c). To see what that costs, a second
`vzrun`, built for the sitting and not kept, spins and looks again
without the sleep for as long as Dawn has work under way. The two were
booted turn and turn about, three runs each, in one sitting.

| Measure | `vzrun` as built | `vzrun` spinning while work is under way |
|---|---|---|
| an empty submit and its work done, back to back, from the client | 1,517 / 1,798 / 1,822 µs | 169 / 169 / 167 µs |
| the same with 200 µs between | 1,544 / 1,822 / 1,808 µs | 203 / 210 / 206 µs |
| from the `gpu` cell, a frame of the client's onto the ring to `vzrun`'s next frame for the stream, mean of every such pair of the run, 2,024 | 1,430 / 1,577 / 1,579 µs | 105 / 110 / 105 µs |
| 16 MiB written, the first of three | 1,561 / 1,195 / 1,005 MiB/s | 1,610 / 1,320 / 1,644 MiB/s |
| 16 MiB written, the second and third | 2,102 to 2,707 MiB/s | 2,198 to 3,222 MiB/s |
| 16 MiB mapped and read, the first of three | 1,922 / 1,970 / 1,855 MiB/s | 2,097 / 1,670 / 1,781 MiB/s |
| 16 MiB mapped and read, the second and third | 3,635 to 3,777 MiB/s | 3,589 to 3,904 MiB/s |
| the whole run | 3,443 / 4,028 / 4,041 ms | 734 / 749 / 737 ms |
| exits, the client and the `gpu` cell | 4,265 and 7,640 / 8,243 / 8,233 | 4,265 and 5,466 / 5,528 / 5,477 |

What to take from it:
- **The look is most of an answer that waits for the GPU.** An empty
  submit has nothing for Metal to do, and how soon Metal says it is done
  was not measured apart. Its answer leaves `vzrun` only at a look,
  which with the sleep comes up to a millisecond after the last one,
  and later by `poll`'s timer on macOS. Spinning instead brings the
  round trip down to a ninth, so most of the rest is the sleep.
- **The relay costs 60 to 240 µs.** That is the gap between the client's
  number and the `gpu` cell's: two hops, each a note and a wake-up. It
  is 59 to 64 µs with the spinning build and 87 to 243 µs as built,
  where the answer comes after the `gpu` cell and the client have both
  gone to sleep. The gap is not exact: the `gpu` cell's mean is over
  every pair of the run, the client's over its back-to-back rounds.
- **The spinning costs a core.** `vzrun`'s ring thread spins for as long
  as any stream has work under way, which for a stream that draws a
  frame a tick is most of the time. That is why it sleeps as built. The
  CPU time was not measured.
- **The bytes.** After the first of three, a write goes at 2.1 to 3.2
  GB/s and a mapped read at 3.6 to 3.9 GB/s. Each passes through the
  client's queue, the `gpu` cell's copy onto or off the ring, and Dawn's
  copy into or out of a Metal buffer. The library copies a page at a
  time, with `decode` and `store` of a 4 KiB record (src/wgpu.g,
  `blit`). How much of the time those copies take was not measured
  apart: no client in C moved the same bytes beside it. A mapped read of
  16 MiB arrives as Dawn's `ChunkedCommand`s of a frame each, and the
  library puts them into the program's memory as they come.
- **The first write and read of a run are slower**, 1.0 to 1.6 and 1.7
  to 2.1 GB/s. Their pages are touched for the first time: the client's
  queue, the program's memory and Metal's buffers.

Beside docs/measurements/m7-a1-gpu-ring.md, which had no cell in the path:
- With both sides asleep, the ring alone made a round trip in 85 to
  100 µs.
- The relay adds its 60 to 240 µs to whatever `vzrun` takes. For a
  request Dawn answers at once, an adapter,
  docs/measurements/m7-a1-gpu-cell.md has 107 to 173 µs for the whole.
- Every write command of these runs carried a multiple of 8 bytes. A
  fix made after them, for a write whose data ends 4 bytes past a
  multiple of 8, changes no frame these runs sent.

Not measured:
- `vzrun`'s CPU time with either build.
- An answer woken by Metal's completion instead of a look, which is
  the cure that keeps the sleep (docs/m7.md 6).
- A submit with work in it.
- The copies in the language apart from the rest, against a client in C.
- A write or a read of another size.
