# 2026-12-14, G4 offline confirmation and recovery

After `gmake`, run `python3 tests/bootstrap.py` on an Apple silicon Mac.
The test uses one disposable 512 MiB disk. This run used an Apple M5 Max
(Mac17,7), macOS 27.2 with 16 KiB host pages, Virtualization.framework,
four vCPUs and 2 GiB RAM. Linux 7.3.3 ran EL0 cells with 4 KiB guest
pages and no nesting.

## Image sizes

Measure the exact executable files with `wc -c` under `_build`.
The comparison starts at `8c75246a`, including the merged boot reader
and worker test from #297. Previously the G first cell existed only
as an instrumented [installation test](g4-install.md).

| Executable | Before, bytes | With confirmation, bytes |
|---|---:|---:|
| bedrock | 400,992 | 401,008 |
| apps/init.bin | 156,968 | 157,240 |
| apps/source.bin | 948,976 | 949,128 |
| apps/bootstrap.g.bin | — | 91,564 |

The staged headless slot holds 492,572 executable bytes including
Bedrock. The first cell leaves 957,012 bytes free in its 1 MiB region.
The separate worker test first cell with inspection and copy probes
is 100,524 bytes. Neither test instrumentation nor the compiler is
required to confirm a boot.

Confirmation uses a 4 MiB zero-initialized array in cell RAM outside
the image. It reads one 2 MiB block, checks the header, clears attempts
and duplicates the block. The writer prepares two blocks in the existing
boot Space and copies the array into them before one synchronous commit.
The trial block and binary cache are outside this write.

## Recovery on the same disk

Each [offline root](../../tests/fixtures/bootstrap/offline/system.g)
checked its child's result of 7. The child's stored visit count identifies
the following boots in order.

| Visits | Selection and outcome |
|---|---|
| 1 | Explicit trial sent readiness and exited. Good stayed empty. |
| 2 | Activated current sent readiness and exited. Current and good both had zero attempts. |
| 3–5 | Same source and program list, different inline build. A stale binding and a refused commit spent two attempts. The previous good ran. |
| 6–8 | Another source exited twice before readiness. The previous good ran. |
| 9 | Explicit current sent readiness. Attempts stayed at two. Good stayed unchanged. |

The [failure fixture](../../tests/fixtures/bootstrap/confirm.c) relinks
only the first cell for visits 3 and 4. It substitutes the previous
build on the confirming read, then makes Bedrock reject the commit
after preparation on the second boot. The normal first cell ran on all
other visits. Between series the complete offline cache listing matched,
the known executable passed the byte check and both C heap fields
matched the seeded vault label and pending retirement.
