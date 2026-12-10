# 2026-12-09, a 33.5 GB blob put, read back and mapped on a 2 GiB guest

A mapped blob stopped at about 2 GiB until a body's extents were
[opened at their first touch](blob-lazy-extents.md), and a put and a read
were [timed to 5 GiB](blob-stream.md). This entry takes the model file
of [the llm plan](../llm_plan.md), 33,518,134,912 bytes, through all
three on a guest with 2,048 MiB: `garden blob put`, `garden blob read`,
and a program whose blob constant it is. It also times a read whose
answers are 2 MiB where they were 8, a change this run made necessary.
[Storing and reading](../file_system.md#blob-constants-in-g) · [Mapping a whole body](../file_system.md#mapping-a-whole-body)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB, with
`driver_async_probe=virtio-pci` on the kernel line. The Mac was shared
with other sessions and busy throughout: its one-minute load average is
given with each figure. "The change" below is 88050ec3, the 2 MiB
answer on 3b695b05, and no figure here is of a later `main`.
`tests/hello` gave 1,259 ns a synchronous NOP and 6 ns batched on the
change, at a load of about 15.

## The workload

One instance runs the gateway, the source cell, `sys.fs` and init on a
new store image of 64 GiB, which `sv` formats at its first boot. The file
is put once and the image kept, so the later boots open the store with
the blob in it. A put's and a read's time is the command's, from its
start to its exit. A put's includes the host's read and hash of the file
and the filesystem's seal, a read's the host's hash of what it read. The
blob is a record of 1,998 extents of 16 MiB, 15,983 blocks of 2 MiB.

## The put

One put, on the build of a4e0336c, at a load of 53 to 64: 210.2 s,
152 MiB a second. The puts of 5 GiB below, at a third of that load,
moved 194 to 252. The Blob ID is the one
the llm plan names, `F5xuatwrLTZfoVY2smFfYGHEoA354UKzxfdhDBNi7zcK`,
and the image holds 31 GiB after it.

## The read, and an answer that fits the port

`garden blob read` asks for the blob a range at a time, and the source
cell answered at most 8 MiB an ask. `sv` keeps 4 MiB for the agent port
while the Mac is not reading (`PORT_OUT_MAX`), and the gateway ends when
a send to the port is refused. So a read went through only while the
Mac drained the port within 4 MiB of the guest. On this Mac, as busy as
it was, it did not always:

| Build | Answer | Reads of the 33.5 GB | Load |
|---|---|---|---|
| a4e0336c | 8 MiB | 104.8 s, 103.8 s, to a pipe | 53 to 64 |
| 3b695b05 | 8 MiB | the gateway ended 8 s into one and 110 s into the next, each on a fresh boot: "a send to the port: sv's buffer for it is full" | 47 to 51 |
| The change | 2 MiB | 109.7 s, 112.4 s, 94.5 s, 112.4 s, one boot | 15 to 45 |

An answer is now at most 2 MiB, one range of the filesystem's. The
command has read all of an answer before it asks for the next, so the
port's buffer is empty at each ask but for records nobody asked for, a
cell's exit, a few hundred bytes each. An answer that fits is then not
refused for the Mac's reading late. A read of the model is 15,983 asks
where it was 3,996, and moves 284 to 338 MiB a second where the two
that finished moved 305 and 308.

The two builds read 5 GiB turn and turn about, each from its own
initramfs with its own `garden`, on a fresh clone of the default store: a
put, then two reads to `/dev/null`. Three boots each, in the order
taken, at a load of 17 to 32.

| | Put | Reads |
|---|---|---|
| 8 MiB answers, 3b695b05 | 24.4 s | 18.6 s, 19.6 s |
| 2 MiB answers | 20.3 s | 16.4 s, 14.6 s |
| 8 MiB answers | 23.0 s | the gateway ended 7.6 s in |
| 2 MiB answers | 25.0 s | 16.1 s, 13.3 s |
| 8 MiB answers | 26.4 s | 17.7 s, 16.6 s |
| 2 MiB answers | 24.1 s | 15.5 s, 15.2 s |

With 2 MiB answers six reads of six finished, in 13.3 to 16.4 s, where
four of five finished in 16.6 to 19.6 s. The smaller answer is no slower
here. Over the sitting three reads of eleven with 8 MiB answers ended the
gateway, the eleven counting two of a 1.9 GiB blob that finished, and
none of ten with 2 MiB.

## The blob constant, mapped and read through

A G program whose one constant is the blob, built on 3b695b05 and loaded
on three boots of that build. Its passes, timed with `monotime`:

1. a byte of each 2 MiB block, front to back, which loads every block;
2. the same again;
3. 400 reads 272 MiB apart, wrapping at the end;
4. a byte of each MiB;
5. a byte of each 4 KiB page, 8,183,139 reads, which faults in every
   page of every window.

| Boot | Load | Start | Each block | Again | 400 apart | Each MiB | Each page |
|---|---|---|---|---|---|---|---|
| 1 | 40 | 4.28 ms | 20.07 s | 21.63 s | 958 ms | 21.61 s | 27.41 s |
| 2 | 78 | 3.98 ms | 45.58 s | 22.21 s | 961 ms | 29.23 s | 24.95 s |
| 3 | 43 | 3.31 ms | 19.52 s | 20.76 s | 865 ms | 24.79 s | 26.43 s |

Every pass gave the sum the same reads give from the file on the Mac.
The start is `garden load`'s figure, from the request to the cell's first
instruction: the cell opens no extent and maps no block before it runs.
A pass over the blocks takes 1.2 to 1.4 ms a block where the Mac was not
at its busiest, 1.4 to 1.6 GiB a second, and every pass loads every block
again, since the pool holds 1 GiB and the cell 64 extents
([the cost](blob-lazy-extents.md#19-gib-119-extents)). Touching every
page adds about 5 s to a pass: 8.2 million page faults. A read far from
the last costs 2.2 to 2.4 ms.

Over one boot `sv` counted 64,340 first accesses and 64,343 blocks
loaded, with no clean unit evicted and 1.37 to 1.85 ms a first access
under the lock on average. The pool held 917,672 KiB of the host's at the
end, and the instance had 42 of that build's 1,024 objects in use after the cell
ended: the cell's own were at most the body's, the Memory of its extents'
ids, 32 KiB, and 64 extents.

## The guest's kernel under the load

On boot 1 the guest's kernel logged "page allocation failure: order:0,
mode:0x40820(GFP_ATOMIC|__GFP_COMP)" three times from a cell's thread,
at 4.9 s, 15.2 s and 91 s, with 16 MiB free, 754 MiB of file pages and
1.1 GiB of shared memory, the pool. The program's sums were right on that
boot as on the others, which logged none. The same line appeared once in
the 5 GiB runs of the entry before this one.

The image's kernel, rebuilt from its sources for a symbol table, names
the trace. A cell touches a window it has no mapping for, the kernel
raises SIGSEGV, and `__send_signal_locked` (kernel/signal.c) asks the
signal queue's slab for the record that carries the signal's info, which
needed a new page that no one could wait for. The kernel then delivers
the signal with its info zeroed. The signal frame still holds the fault's
address and syndrome, and the cell's handler (`linux/cell/launcher.c`,
`fault`) reads those, so a fault loses nothing. A kernel changed to drop
the info of every SIGSEGV read the model through the same passes with the
same sums, between 32,768 and 65,535 signals without info. A breakpoint
is the exception: a failed check's SIGTRAP gets its syndrome from the
info, so without it `sv` prints "fault: unknown reason" where it prints
"fault: BRK instruction", for a cell that ends either way.

A control boot on the image's own kernel, reading the model through the
same passes with the same sums, logged a second kind once: "page
allocation failure: order:1" with the same mode, from a thread of `sv`,
which the kernel names `init`, with 39 MiB free. A block `sv` read with
`pread64` set off the kernel's readahead, and virtio-blk asked for two
pages to hold a request's table of indirect descriptors. Without them the
ring holds the request's descriptors itself (drivers/virtio/virtio_ring.c,
`virtqueue_add_packed`), and a request it has no room for goes back on
the block layer's queue (drivers/block/virtio_blk.c,
`virtblk_add_req_batch`), so a read loses nothing either.

Memory is that tight because `sv` reads the store's blocks with `pread64`
and no `O_DIRECT` (`sv/store.c`): a block loaded into the pool stays in
the device's page cache too, with what the kernel read ahead of it. The
kernel can take those pages back at any time, so no cell loses memory to
them, but through a long read the guest stays near its least free memory,
where an allocation that cannot wait sometimes fails.

## Not measured

A quiet Mac: every figure here has other sessions' load in it. The
store read with `O_DIRECT`. A second cell mapping the model while the
first reads. The llm cell reading its model through a constant: it reads
by `maprange`, 33 to 34 s for the whole model
([the llm plan](../llm_plan.md)). The Pi.
