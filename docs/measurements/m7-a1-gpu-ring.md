# 2026-11-10, M7 A1: the GPU ring

docs/m7.md 3 and cell/gpu.h: the memory through which the cell that
holds the GPU and `vzrun` pass frames, a Memory object of three 2 MiB
pieces that `vzrun` maps from the Mac by guest-physical address, with a
console port for the knock that wakes a sleeping side. Three sets of
numbers: what this change's `apps/gpuring` prints, and the two spikes'
that the design rests on (branches `m7-s1-ring-spike` and
`m7-a1-ring-cell-check`, not merged, the full write-ups in their commit
messages). Apple M5 Max (Mac17,7), macOS 27.2, the Garden image
(Linux 7.3.3) under Virtualization.framework, 4 KiB host pages, 4
CPUs, 2048 MiB, every boot on a clone of the store (`incognito=1`). A
cell is a nested VM; `sv` is not. The Mac was not idle: other sessions
built and booted Garden images beside these.

**This change**, `./run.sh incognito=1 gpu=0 _build/apps/gpuring.bin`,
three boots. A round trip is `GPU_OPEN` out and `GPU_GONE` back, 16
bytes each way through the two queues, since this `vzrun` serves no GPU.

| Measure | Boot 1 | Boot 2 | Boot 3 |
|---|---|---|---|
| both sides awake, ns per round trip, 20,000 | 314 | 305 | 307 |
| `vzrun` asleep, the cell spinning for the answer, 500 | 37,495 | 37,686 | 71,528 |
| both asleep, a knock each way, 500 | 37,774 | 38,103 | 72,008 |
| back to back with the holder's receive (spin `GPU_SPIN_NS`, then sleep), 20,000 | 324 | 318 | 322 |
| the cell's exits for the run, 41,001 round trips | 1,055 | 1,054 | 1,054 |
| the GPU port, bytes in and out | 501 and 1,039 | 501 and 1,038 | 501 and 1,038 |

- A round trip with both sides awake costs a third of a microsecond and
  no exit: nothing of the ring's traffic leaves the cell.
- A sleeper makes it a hundred times dearer. The cell's knock is a
  message on the GPU Channel, one nested exit of about 29 us
  (`apps/hello`'s number), and the rest is `vzrun`'s wake-up.
- Both asleep costs the same as `vzrun` asleep alone, because the cell
  knocks and waits in one doorbell (`cell_msg_send_wait`): its wait runs
  beside `vzrun`'s work. With the wait a doorbell of its own, as the
  first form of the test had it, the same round trip was 83 us when 139
  of 500 found the cell asleep, against 39 us when 2 did.
- Boot 3's two sleeping numbers are twice the others', on every one of
  its 1,000 sleeping round trips and on none of its 40,000 waking ones:
  where the host put the threads for that boot, as the call spike saw
  for one pass (send-wait-one-doorbell.md).
- `GPU_SPIN_NS` is 50 us from these: about one sleeping round trip, so
  that a reader that spins and then sleeps anyway has lost at most what
  the sleep costs.
- After the review's fixes (the pause when `vzrun` waits for room, the
  flag taken back after a wake, the piece proved one huge page in
  `/proc/kpageflags`) and with the test's flow-control step, three more
  boots: 305 / 309 / 305 ns awake, 37,554 / 37,506 / 37,714 with `vzrun`
  asleep, 38,060 / 37,832 / 37,750 with both asleep, 310 / 311 / 315
  back to back, and 1,057 or 1,058 exits for 181,001 round trips. The
  step opens 140,000 streams, takes no answer until the queue toward
  the cell is full, 131,072 of them, and for 30 ms after, and then
  finds every answer in order. A second review showed that the step's
  first form, which only sent before it took, never filled the queue:
  `vzrun` answers more slowly than the cell sends, and found no room
  0 times in three runs. With the step as it is now, three boots: 342 /
  309 / 298 ns awake, 37,878 / 37,714 / 37,869 with `vzrun` asleep,
  48,778 / 37,764 / 62,690 with both asleep, 1,058 exits each.
- A third review showed that the test's receive never looked at
  `closed`, so that a ring closed while the queue toward the cell was
  full left the cell asleep on an empty queue for ever. The last step
  is now that case: 131,072 streams answered and none taken, then the
  bad index. Three boots: 317 / 313 / 321 ns awake, 37,803 / 38,018 /
  72,079 with `vzrun` asleep, 66,324 / 38,415 / 72,552 with both
  asleep, 1,058 to 1,060 exits for 312,073 round trips. The sleeping
  numbers went between 38 and 72 us from boot to boot all day, the
  waking ones stayed within a tenth.
- On `main` with the hand-off of hand-off.md merged in, three boots: 313
  / 312 / 316 ns awake, 71,166 / 37,924 / 37,759 with `vzrun` asleep,
  90,852 / 38,112 / 38,155 with both asleep, 1,058 or 1,059 exits. The
  ring's one cell wakes nobody, so the hand-off has nothing to do here.
- A boot without `thp_anon=2M:always` ends with `sv: gpu: the ring is
  not on huge pages`, in the reviewer's three boots and in one of ours.
- `apps/hello` after the change: 29,036 ns per sync round trip, 31 ns
  batched. `apps/compositor` with `apps/rects`, `frames=2`: the frames'
  hash as before, a595d1d4f6dd2afa.

**The spike before it (S1)**: `sv` itself on the guest's side, no cell.
Two 2 MiB pieces of `sv`'s own memory, a 1 MiB queue each way, 256 MiB
through the ring with a copy on each side, 16 MiB through a console port
alone; three boots.

| Measure | The ring | A console port alone |
|---|---|---|
| guest to host, bulk | 14.9 to 16.2 GiB/s | 3.2 to 4.2 GiB/s |
| host to guest, bulk | 14.6 to 15.1 GiB/s | 3.7 to 3.8 GiB/s |
| round trip, both sides spinning, ns | 364 to 367 | |
| round trip, each side asleep, us | 38.0 to 38.7 | 37.4 to 38.2 |

What keeps the ring where it is: after a write to
`/proc/sys/vm/compact_memory` with a gigabyte of small pages of which
every other one had been given back, of 4,096 small pages each, three
boots:

| Memory | Small pages moved |
|---|---|
| small pages, not locked | 3,936 / 1,093 / 3,936 |
| small pages, locked with `mlock` | 4,096 / 0 / 4,096 |
| huge pages, not locked | 0 / 0 / 0 |
| the ring, huge and locked | 0 / 0 / 0, and `vzrun` still read what `sv` wrote |

A huge page stays and `mlock` pins nothing, which is the kernel's rule
(mm/compaction.c, `skip_isolation_on_order`). `sv/gpu.c` therefore asks
for no memory of a special kind and checks each piece in the pagemap.

**The check between them**: the ring as an ordinary Memory object from
`sv`'s pool, not locked, in a cell's hands (`apps/ringcell` on the
spike's branch), three boots.

| Measure | |
|---|---|
| round trip, cell and `vzrun` both spinning, ns | 251 to 252 |
| cell to host, 256 MiB | 13.3 to 15.4 GiB/s |
| host to cell, 256 MiB, the cell checking every byte | 3.0 to 3.2 GiB/s, none wrong |
| the cell's exits for the run | 29 |
