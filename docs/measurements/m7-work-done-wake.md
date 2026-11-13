# 2026-11-13, M7: `vzrun` woken when Metal says work is done, an empty submit's round trip

What an answer that waits for the GPU costs once `vzrun`'s ring thread is
woken by Metal's completion, where before it looked at Dawn's events every
millisecond (docs/m7.md 6, "Progress"). Nothing here is on the
cell-to-`sv` path. The usual machine: Apple M5 Max (Mac17,7), macOS
27.2, the Garden image (Linux 7.3.3) under Virtualization.framework with
nested virtualization, 4 KiB host pages, 4 CPUs, 2048 MiB, Dawn at
chromium/7895 on Metal, every boot on a clone of the store. The Mac was
not idle: its load average was 2.7 to 4.2 through the sitting.

`./run.sh incognito=1 gpu=0 _build/apps/gpu.bin
_build/apps/wgpubench.g.bin`, under `/usr/bin/time -l`. `apps.wgpubench`
(src/apps/wgpubench.g) asks for an adapter, a device and the queue,
then:
- Submits a command buffer with no command and waits for the queue's
  work-done answer, 1,000 times back to back, and again 1,000 times
  with 200 µs between, longer than the 50 µs the `gpu` cell and `vzrun`
  spin before they sleep (`GPU_SPIN_NS`).
- Writes 16 MiB into a buffer and waits for the write's work done,
  three times.
- Copies that buffer into one mapped for reading, waits for the copy,
  and times the map alone, three times, every byte checked.

The `gpu` cell's line at the stream's end gives the time from a
client's frame going onto the ring, with none of `vzrun`'s for the
stream since, to `vzrun`'s next frame for that stream, as a mean over
every such pair of the run, 2,023 or 2,024 of them, and how many times
it knocked on `vzrun`'s pipe, which it does when `vzrun`'s ring thread
sleeps. `run.sh` executes `vzrun`, so `time` measures `vzrun`'s own
process: the guest runs in Virtualization.framework's process,
`com.apple.Virtualization.VirtualMachine`, and its CPU time is not in
these numbers. What `vzrun` spends is its ring thread, Dawn and Metal's
threads in it, and its main thread.

Three `vzrun`s, booted turn and turn about, five runs each, in one
sitting:
- **Old**, main's as rsms/garden#136 left it: the ring's thread sleeps
  in `poll` for at most `LOOK_MS`, 1 ms, while Dawn says work is under
  way, and looks again.
- **First**, the change's first version: the shim follows each submit
  and each work-done a stream's server asks for with a work-done of its
  own, in Dawn's spontaneous mode, whose callback, on Metal's completion
  thread, only sets a flag and writes a byte into the ring thread's
  pipe. The 1 ms look stays for work no wake-up announces. Every
  wake-up by the pipe starts a new spin of `GPU_SPIN_NS`, one by a byte
  left over from a flag the thread took while awake too.
- **New**, the change as it is: the same, but a wake-up that came by
  the pipe alone and finds nothing due sleeps again without a spin.

| Measure | Old: a look every millisecond | First: a spin after every byte | New: no spin after a left-over byte |
|---|---|---|---|
| an empty submit and its work done, back to back, from the client | 1,511 / 1,510 / 1,523 / 1,503 / 1,498 µs | 104 / 114 / 119 / 104 / 107 µs | 166 / 169 / 158 / 152 / 153 µs |
| the same with 200 µs between | 1,542 / 1,554 / 1,666 / 1,531 / 1,528 µs | 186 / 185 / 190 / 186 / 186 µs | 192 / 198 / 192 / 181 / 189 µs |
| from the `gpu` cell, a frame of the client's onto the ring to `vzrun`'s next frame for the stream, mean of the run | 1,436 / 1,433 / 1,472 / 1,427 / 1,427 µs | 65 / 65 / 68 / 64 / 65 µs | 97 / 99 / 92 / 88 / 90 µs |
| knocks from the `gpu` cell to `vzrun` | 2,060 to 2,063 | 1,083 to 1,165 | 2,060 or 2,061 |
| exits, the `gpu` cell | 7,367 to 7,646 | 4,374 to 4,545 | 5,357 to 5,377 |
| the client's run, `sv`'s wall time | 3,432 / 3,444 / 3,575 / 3,414 / 3,406 ms | 656 / 664 / 674 / 652 / 656 ms | 722 / 732 / 716 / 694 / 705 ms |
| `vzrun`, CPU time (user and system) | 0.33 / 0.33 / 0.35 / 0.32 / 0.31 s | 0.32 / 0.33 / 0.34 / 0.31 / 0.31 s | 0.25 / 0.25 / 0.25 / 0.23 / 0.24 s |
| `vzrun`, wall time from start to exit | 3.71 / 3.74 / 3.87 / 3.70 / 3.68 s | 1.13 / 0.96 / 0.96 / 0.93 / 0.94 s | 1.18 / 1.03 / 1.00 / 0.97 / 0.99 s |
| 16 MiB written, the first of three | 1,235 to 1,515 MiB/s | 1,437 to 1,544 MiB/s | 1,477 to 1,566 MiB/s |
| 16 MiB written, the second and third | 2,551 to 2,983 MiB/s | 2,924 to 3,161 MiB/s | 2,818 to 3,105 MiB/s |
| 16 MiB mapped and read, the first of three | 1,917 to 2,015 MiB/s | 1,920 to 2,040 MiB/s | 1,890 to 2,056 MiB/s |
| 16 MiB mapped and read, the second and third | 3,328 to 3,820 MiB/s | 3,477 to 3,754 MiB/s | 3,374 to 3,861 MiB/s |

The client's exits were 4,265 in every run, and every run ended with
"no error from the device; ok".

What to take from it:
- **The wake-up takes the look's wait away.** An empty submit's round
  trip falls from 1.50 to 1.52 ms to 152 to 169 µs, and to 88 to 99 µs
  as the `gpu` cell sees it. docs/measurements/m7-a2-wgpu.md had a
  `vzrun` built to spin while work was under way at 167 to 169 µs, and
  105 to 110 µs from the `gpu` cell, in another sitting, where the old
  build was 1.52 to 1.82 ms: the wake-up is about as fast as the spin.
- **It costs less CPU than the look did.** `vzrun` spent 0.23 to
  0.25 s on a run against 0.31 to 0.35 s, with the same work done in
  about a quarter of the time. How much of either is the run's start and end
  was not measured apart.
- **The first version was faster back to back, at the old build's
  CPU time.** Its round trips back to back were about 50 µs shorter,
  28 µs as the `gpu` cell saw them, and alike with 200 µs between; it
  was knocked half as often, and spent 0.31 to 0.34 s. When work was
  done while the ring's thread was awake, the first version spun a
  second time on the byte that was left. That the second spin caught
  the client's next request, which then needed no knock, is inferred
  from the knocks, not measured: with this build that request reaches
  the ring 62 to 70 µs after an answer, the relay's round trip, past
  `GPU_SPIN_NS`, and in the first version's runs the relay was 39 to
  52 µs, so some of them a single spin would have caught. The change as
  it is spins `GPU_SPIN_NS` after each event and no more, as the ring's
  other waits do: a spin long enough to catch a client's next request
  is a question of `GPU_SPIN_NS` itself (cell/gpu.h), not of a byte
  that happens to be left over.
- **The relay is now most of the round trip.** The client's number
  less the `gpu` cell's is 62 to 70 µs, two hops of a note and a
  wake-up each. What is left on `vzrun`'s side, 88 to 99 µs, is Metal
  saying the empty command buffer is done, the wake-up through the
  pipe, Dawn's events, the frame back, and a sleep and a knock when the
  client's next request comes after the spin; those were not measured
  apart.
- **The `gpu` cell exits less** with the same knocks, 5,357 to 5,377
  against 7,367 to 7,646. What the exits that went were was not looked
  into.
- **A write waits for its work done once**, and the look was a part of
  a 5 to 7 ms write: the writes after the first went 2,818 to
  3,105 MiB/s against 2,551 to 2,983, ranges that overlap. The mapped
  reads are alike; `apps.wgpubench` times a map after it has waited for
  the copy's work done, so the map itself waits for no GPU work.

## With a window

`apps/gpugradient` draws 1,200 frames on the window's surface, one at
every tick of the screen, each a submit and its present, and says how
many ticks went by without one (docs/m7.md 6). `./run.sh incognito=1
display=1 gpu=0 _build/apps/gpu.bin _build/apps/gpugradient.bin`, Old
and New turn and turn about, later the same day, the load average 2.0
to 2.7, in a sitting that began after a minute in which nobody touched
the Mac. The window was on
the Mac's built-in Liquid Retina XDR display at 120 Hz, the only display
online, and the surface 2560 by 1600 pixels, two to a point. The Mac's
HID idle time was read after every run: a key was pressed 2.4 s before
the end of New's first, which is left out with its second tick without
a frame, at frame 1,004, near the key; a pair after it, New then Old,
gives each build at least three runs nobody touched.

| Measure | Old: a look every millisecond | New: woken at done |
|---|---|---|
| frames a second | 119 / 119 / 120 / 119 | 119 / 119 / 120 |
| ticks of 1,200 without a frame | 1 / 1 / 0 / 2 | 1 / 1 / 0 |
| from the `gpu` cell, a frame of the client's onto the ring to `vzrun`'s next frame for the stream, mean of the run | 1,599 / 1,633 / 1,666 / 1,601 µs | 1,421 / 1,405 / 1,317 µs |
| frames on the glass, of 1,200 drawn | 1,197 / 1,198 / 1,195 / 1,197 | 1,198 / 1,196 / 1,198 |
| from Dawn's present to the glass, mean | 23.4 to 23.5 ms | 23.4 ms |

Both keep the screen's rate. The `gpu` cell's mean falls by about
0.2 ms; what it is made of, the present and the wait for the next tick
among it, was not measured apart. `dawntest=surface`, the
self-test's frames on a layer in no window, passed with both builds.

Not measured:
- The ring thread's CPU time apart from the rest of `vzrun`.
- A map that waits for the GPU, right after a submit.
- A map after a write with no submit between, and an asynchronous
  pipeline's creation: work no wake-up announces, which waits for the
  1 ms look as before.
- What the extra work-done per submit and per work-done costs Dawn.
- A submit with work in it.
