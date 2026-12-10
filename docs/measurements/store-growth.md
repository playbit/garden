# 2026-12-09, a store whose volume grows: hello, opens and a growth

Store format version 7 lets the volume double as it fills, from a first
volume of 8 GiB, on images of 1 TiB (docs/store.md, "The device"). This
entry times what a store's every boot does before and after the change,
and a growth with its put and its verification.

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, with `driver_async_probe=virtio-pci`
on the kernel line. Other sessions shared the Mac. Their builds kept the
one-minute load average at 30 to 85, and one other Garden instance ran
throughout. Before is main at 3b695b05, from its initramfs saved before
the change. After is the change on that commit. The change was then
rebased onto c92717f3 without conflicts and was not timed again.

## What did not move

The two builds took turns in one sitting, three turns. Each turn booted
a fresh image twice: the first boot formats the store, the second opens
it. Before's images were 16 GiB, as main makes them, and its sv formats
the whole device. After's images were 1 TiB, with a first volume of
8 GiB. A range is over the three turns.

| | before | after |
|---|---|---|
| `tests/hello`, a synchronous NOP, the formatting boot | 1,571 to 1,626 ns | 1,515 to 1,601 ns |
| the same, the opening boot | 1,500 to 1,712 ns | 1,504 to 1,714 ns |
| a batched NOP | 7 to 8 ns | 7 to 9 ns |
| the store's open, 2 objects | 3.19 to 3.50 ms | 3.29 to 3.54 ms |

The load makes hello's round trip about a third slower than the current
row in the README. Neither build is faster.

## A growth

A named instance (`garden boot -n grow`) ran the gateway, the source
cell and `sys.fs` on the 1 TiB image that `garden` made at its first
boot. `garden blob put` put files of 2 GiB of random bytes, a fresh file
each time, timed from the command's start to its exit. One run.

| | |
|---|---|
| puts 1 to 4, into the 8 GiB volume | 8 to 11 s each, about 200 MB a second |
| put 5, during which the volume grew to 16 GiB | 18 s |
| the growth: `sv_flush`, then `ostore_expand` | 447 µs |
| the Mac's disk held, after the five puts | 10 GB of the image's 1 TiB |
| `tools/verify-store.c`: every page of the 16 GiB volume read and checked | 52 s, ok |
| the open at the next boot, 661 objects, 16 GiB | 9.0 ms |

The fifth put took about twice as long as the others. Where the time
went was not measured: the growth's own work is the 447 µs above, and
the flush after it writes the free-space area's 131 items twice and
four superblocks with four syncs. Two blobs read back byte for byte,
including the fifth.

The tables sv holds for the volume are about half a byte a page: 1 MiB
at 8 GiB, 2 MiB at 16 GiB, 130 MiB at 1 TiB. They are reserved for the
device's largest volume and backed as the volume grows. This was
computed from `work_layout` in `lib/ostore.c`, not measured.

## Kills

The same store, 16 GiB with 10 GiB used, ran eight turns. Each turn:

1. Boot, and start a put of a fresh 2 GiB file.
2. `kill -9` vzrun at a random time, 3 to 15 s in, or as soon as the
   console said the volume grew. The console was polled every 10 ms.
3. Run the verifier on the image.

Every turn verified. Two kills came right after a growth, one on each
side of the flush that writes the front copies:

| turn | growth | what the verifier and the next boot found |
|---|---|---|
| 7 | 16 to 32 GiB, 949 µs | the volume of 16 GiB, generation 1,574, 66,816 pages free: the kill came before a front copy was written |
| 8 | 16 to 32 GiB again, 796 µs | the volume of 32 GiB, generation 1,694, 4,256,506 pages free: it came after |

After the eight turns, a boot opened the 32 GiB volume in 7.7 ms, with
1,035 objects. Halted, it verified again. In turns 3 to 6 the put that
followed a killed put kept little or nothing, so the store did not
fill; why was not looked into. A kill loses what the guest had not yet
written, not the Mac's cache: it is not a power loss.
