# 2026-12-22, N8.6, rebuilding the source compiler

The G source compiler at `4c089b61d` rebuilt itself from a frozen
`tests.compiler.scan.main` closure. The closure includes the reader,
checker, SSA builder, ARM64 backend and flat linker. It uses the test
port. The installed Source driver and the rest of the Garden image
remain outside this rebuild.

Run `python3 -Bu tests/compiler/selfhost.py` after `gmake`. This sample
used an Apple M5 Max, macOS 27.2, 16 KiB host pages and a non-nested
Garden Linux 7.3.3 VM with four CPUs and 2 GiB. Each row starts a fresh
VM. Elapsed time covers the host request through receipt of the complete
executable, including transport. It excludes VM boot and freezing the
source. The [Linux RSS bound](native-bootstrap.md#fresh-cell-cost)
includes the subsequent small probe in the same compiler cell.
These are single builds, without a performance comparison.

| Compiler running | Output | Bytes | ms | RSS bound KiB |
|---|---|---:|---:|---:|
| C-built G seed | Stock 1 | 1,510,416 | 636.74 | 87,020 |
| Stock 1 | Stock 2 | 1,510,416 | 1,466.20 | 87,228 |
| Stock 2 | Stock 3 | 1,510,416 | 1,467.25 | 87,044 |
| Stock 3 | Edited 1 | 1,510,464 | 1,460.69 | 87,060 |
| Edited 1 | Edited 2 | 1,510,464 | 1,469.20 | 86,992 |
| Edited 2 | Edited 3 | 1,510,464 | 1,464.60 | 86,944 |
| Edited 3 | Restored 1 | 1,510,416 | 1,471.53 | 87,004 |
| Restored 1 | Restored 2 | 1,510,416 | 1,471.55 | 87,084 |

All three stock outputs and Restored 2 were byte-identical, with SHA-256
`e3f10e7dd7abb7a8b90b9a382f45d03ada7e608332aa8b64d3eb16b268273759`.
Edited 2 and 3 shared SHA-256
`67704cdc0dfa9a90d678a090ba64cb5b1cf43d975dfc9465447a04d541633790`.
The edit selected a 32-bit MOVZ for 42. ARM64 zero-extends this write.
Only the width bit changed in one instruction of the print probe and
24 instructions between the first and second builds after each switch.

The host supplied the C-built seed (1,348,308 bytes), target (34),
runtime page (703), SDK bundle (631,132) and measurement initramfs
(152,721,408). The stock request including target support was 2,574,837
bytes and the edited request 2,574,873. The script prints their sizes
and SHA-256 hashes. The host snapshot tool freezes these requests
before the first stage. The isolated compiler and init have no build
port. The harness checked for zero guest compiler service jobs and
zero store commits. The separate comparisons against C run after rollback.
