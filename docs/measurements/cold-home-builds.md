# Cold Home builds, 2026-12-12

M5 Max (Mac17,7, macOS 27.2) and M1 Max (macOS 27.0), both with
16 KiB host pages. Virtualization.framework ran Garden Linux 7.3.3
with four vCPUs, 2 GiB RAM, 4 KiB pages, EL0 cells and no nesting.
These are individual wall times. Load varied between runs.

## Boot by hash

Use the [Home root procedure](boot-home.md) with a fresh 512 MiB disk
for each pair. The first boot compiles the G root and Home, publishes
both and reaches ready. The second uses the same slot without a compiler.
Neither starts a graphical desktop.

| Host and build | Cold | Offline |
|---|---:|---:|
| M5 Max, 3a21fb25, previous package | 46.76 s | 0.34 s |
| M1 Max, 8d7436eb with the new worker and callers | 53.41 s | 0.35 s |

[Earlier runs](boot-home.md#isolating-the-publication-limit) failed after
63.98 and 64.29 s. The new budget gives a slow job more time. The compiler
executable, flags and input limits are unchanged. The service grew from
46,832 to 48,304 bytes and uses one pidfd while waiting on a child.

## Isolating the deadline

Run `garden src build sys.home.main` on fresh disks with the longer
Source and init waits. Use disposable images with separate SDK identities
as in `tests/source-build.py`. A test executable in the compiler child
waits on a private futex before executing the pinned LLVM for Home.
The service starts its clock before that wait. The times below include
source checking, emission of 9,370,622 bytes of C and delivery of the
result. The distributed image contains no delay.

| Service | Host | Added wait | CLI time | Result |
|---|---|---:|---:|---|
| Previous 60 s | M5 Max | 65 s | 99.52 s | Expired between compilation and linking |
| New 120 s | M1 Max | 65 s | 115.41 s | Linked, byte-identical to the Mac reference |
| New 120 s | M5 Max | 135 s | 123.27 s | Killed and reaped the sleeping compiler, returned service status 3 |

With the old package, the child finished with status 0 even after its
deadline. A guest probe found that `setitimer(ITIMER_REAL)` returned
`ENOSYS`. The new service polls the child's pidfd with the remaining
time. The overdue child had wait status 9 and no linker ran.

Without a delay, the final image on the M1 Max built Hello in 1.24 s
and Home in 51.72 s in the [compiler parity test](../../tests/compiler-parity.py).
Home was 1,308,956 bytes, SHA-256
`4c4a68de8a5ec6b6476a17e1ecbc3438d8bdf538b5d55c9d2fddc833684c95f1`.

On the shared M5 Max with a one-minute load average of 280 at the
end of the test, the same cold Home build exhausted the 120 s budget.
The service reaped Clang and returned the deadline error. The budget
counts time the host spends scheduling other work.
