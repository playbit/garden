# 2026-12-05, a file of the Mac's into sys.fs and back

On the [M5 Max Garden VM](README.md#november-2026-mac-setups) in EL0
process mode, 2,048 MiB and four vCPUs, single runs on the shared Mac with
another session's instance running. The tree was `e810ca28`, the put's
gateway `6642a2bd` (`e9471f5e` changes only a refused send). `tests/hello`
gave 23.0 to 23.3 µs a synchronous NOP that day.
[Recipe](../running.md#a-file-of-the-macs-in-the-filesystem)

`garden fs put` sends a MiB a record, four ahead of their `DONE`s. The
seal is `sys.fs` hashing the draft and installing its descriptor. The
read-back is `tests.fsblobread` on a payload grant: the first range waits
for the grant's verification of the whole payload, and the rates are of
the ranges after it, with each range copied out with `memread` and hashed
in the cell; "mapping" counts the `maprange` calls alone.

| File | Put | Seal | Grant's verification | Read-back | `maprange` alone |
|---|---:|---:|---:|---:|---:|
| 4 GiB of random bytes | 69.6 s, 61 MB/s | 3.3 s, 1,288 MB/s | 3.4 s | 8.0 s, 533 MB/s | 4.7 s, 905 MB/s |
| The 33,518,134,912-byte GGUF model | 560.2 s, 59 MB/s | 27.1 s, 1,235 MB/s | 25.3 s | 62.3 s, 537 MB/s | 36.6 s, 914 MB/s |

The model's store image, 64 GiB sparse, holds 31 GiB after the put.

The put's rate is the agent port's. Fifty `FS_WRITE` records of a MiB
that the gateway refuses at once, with no put open, went at 57.8 MB/s:
the gateway pulls the port's messages one credit at a time, 4,000 bytes
each, about 69 µs a message. `sys.fs`'s copy into the draft is hidden
behind it. Pulling several messages while a long record is still
arriving is the lever, in the gateway's main loop.
