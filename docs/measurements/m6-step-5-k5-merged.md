# 2026-11-09, main's K5 merged into the M6 step 5 branch

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups). M6 step 5 with
K5 at 7dfa4db. The old store tested format version 1 refusal. Other runs used
fresh version 2 images from `build.sh`. For a new named instance, the server
returned the store path in the boot result so diagnostics could not interrupt
its stdout protocol.

| Measure | Result |
|---|---|
| the version 1 image under the merged `sv` | `sv: store: /dev/vda is a format version 1 image; this sv writes version 2`, then the run's end; `run.sh` exits 0 either way, since vzrun does not read the console |
| headless runs on the fresh store | `apps/hello` 30,609 ns per sync round trip, 33 ns per batched op; `apps/clicker` `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s "Hello Garden"; `apps/fault`; `garden test`'s refusals and a pong in 83 µs |
| `garden_boot` of a new named instance through the server | `created _build/pick.store.img, the instance's own store, sparse` as the result's first line, up in 313 ms; the load's first frame 8.7 ms after; the halt; the server's exit halting it in 111 ms |
| two `apps/kvsync` on fresh named stores, `garden link a b` | one root hash on both, 485 and 754 bytes, 30 ms |
