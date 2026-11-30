# 2026-11-06, M2 step 3, the dirty log on RAM

[M2 step 2 setup](m2-step-2-superblocks.md) with `KVM_MEM_LOG_DIRTY_PAGES` on
cell RAM. On arm64 a first write to a fresh stage-2 page both maps and marks it
in one fault. Write protection takes effect after `KVM_GET_DIRTY_LOG` clears
the log. These runs read it only at exit.

| Run | Result |
|---|---|
| `apps/hello` alone, 3 runs | 33,145, 30,983 and 31,173 ns per sync round trip, 33 ns batched, 1,001,033 exits: within M1's 29 to 34 µs |
| `apps/hello`'s RAM dirty at exit | 52 pages: the ring, the stack, the runtime's tables and data |
| `apps/memory`, `apps/channel`, `apps/wait` | 37 pages each; `apps/memory`'s 1 MiB object is not RAM |
| `apps/ping` with `apps/pong` | 123,157 ns per round trip (118 to 120 in m1-after-completion-queue.md); 52 pages each |

The one `KVM_GET_DIRTY_LOG` per cell, at exit, is not on any measured
path. The image load and the boot info are sv's writes through the host
mapping and are not in the count.
