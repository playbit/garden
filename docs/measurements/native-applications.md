# 2026-12-22, N8.5 and N8.6, application builds from frozen source

At `3db85d922`, the third stock compiler generated 42 Garden binaries
from frozen source. Run `python3 -Bu tests/compiler/applications.py`
after `gmake`. The C-built seed starts the [rebuild](native-selfhost.md).
Each compiler stage and each application build starts in a fresh
Garden Linux 7.3.3 VM with four CPUs and 2 GiB on an Apple M5 Max,
macOS 27.2, 16 KiB host pages, without nesting.

Each elapsed time covers one host request through receipt of the binary,
including peer transport and excluding boot and snapshot preparation.
Other tests ran concurrently. The [RSS bound](native-bootstrap.md#fresh-cell-cost)
covers the whole compiler cell, including the small probe for compiler
stages. The recorded applications target Mac. The test port, supplied
runtime page, SDK and host snapshot tool are still required.

The seed was 1,638,244 bytes, SHA-256
`1282982d868a4b881480c14ae2377c12c3f1fb728357fe10476cede9fb3e0133`.
The host supplied a 153,020,416-byte measurement image, 34-byte target,
703-byte runtime page and 631,132-byte SDK. Stock and edited requests
were 3,077,986 and 3,078,022 bytes. Stock stages 1 through 3 and restore 2
had SHA-256
`fff4fe03a75a63235800cecbbb1cf0b988b6fbb627e8b5aa70b815282b277665`.
Edited stages 2 and 3 had SHA-256
`e71365fad65aff5a11d8e1479952e3b571f3e105008ab37d49f9e6aaac6a5b3b`.

| Output | Bytes | ms | Compiler RSS bound KiB |
|---|---:|---:|---:|
| `stock1` | 1,836,096 | 810.31 | 104,376 |
| `stock2` | 1,836,096 | 1,856.36 | 104,676 |
| `stock3` | 1,836,096 | 1,883.32 | 104,672 |
| `edited1` | 1,836,144 | 1,885.48 | 104,740 |
| `edited2` | 1,836,144 | 1,860.98 | 104,728 |
| `edited3` | 1,836,144 | 1,875.54 | 104,744 |
| `restore1` | 1,836,096 | 1,868.34 | 104,704 |
| `restore2` | 1,836,096 | 1,877.03 | 104,732 |
| `sketch.main` | 426,000 | 251.00 | 25,980 |
| `sys.fs.main` | 894,148 | 646.55 | 46,876 |
| `sys.gateway.main` | 217,488 | 76.33 | 20,904 |
| `sys.gpu.main` | 144,752 | 32.09 | 20,904 |
| `sys.home.drawings.main` | 2,101,392 | 1,640.24 | 151,348 |
| `sys.home.main` | 1,956,720 | 1,392.92 | 115,516 |
| `sys.replicator.main` | 190,448 | 51.32 | 20,904 |
| `sys.ui_gallery.main` | 665,536 | 446.48 | 44,268 |
| `sys.vault.main` | 325,808 | 105.48 | 20,904 |
| `tests.compiler.session.main` | 97,088 | 6.08 | 20,904 |
| `tests.entry_bytes.main` | 74,336 | 4.62 | 20,904 |
| `tests.entry_empty.main` | 14,588 | 3.86 | 20,872 |
| `tests.entry_note.main` | 86,688 | 4.48 | 20,904 |
| `tests.fs_aliases.main` | 134,544 | 26.88 | 20,904 |
| `tests.fs_copy.main` | 135,776 | 26.85 | 20,904 |
| `tests.fs_copy_cancel.main` | 125,616 | 17.58 | 20,904 |
| `tests.fs_cross.main` | 957,796 | 650.91 | 47,648 |
| `tests.fs_founder.main` | 110,688 | 12.41 | 20,904 |
| `tests.fs_moves.main` | 138,176 | 29.04 | 20,904 |
| `tests.fs_namespace.main` | 147,824 | 30.50 | 20,872 |
| `tests.fs_refs.main` | 124,832 | 21.24 | 20,904 |
| `tests.fs_scope.main` | 143,664 | 24.43 | 20,868 |
| `tests.funded.main` | 143,136 | 38.92 | 20,868 |
| `tests.funded_counter.main` | 116,016 | 4.88 | 20,904 |
| `tests.funded_parent.main` | 97,744 | 5.20 | 20,868 |
| `tests.kvr_burst.main` | 144,288 | 27.62 | 20,872 |
| `tests.llm_probe.main` | 138,784 | 23.63 | 20,872 |
| `tests.reach.main` | 130,288 | 20.86 | 20,916 |
| `tests.reopen.clip.main` | 132,544 | 28.45 | 20,916 |
| `tests.reopen.main` | 184,880 | 69.39 | 20,916 |
| `tests.reopen.owner.main` | 929,520 | 618.29 | 50,660 |
| `tests.reopen.pad.main` | 125,280 | 6.83 | 20,868 |
| `tests.reopen.worker.main` | 572,160 | 346.80 | 35,020 |
| `tests.sketch_demo.main` | 950,640 | 667.00 | 57,724 |
| `tests.sketch_demo.viewer.main` | 369,264 | 238.18 | 25,100 |
| `tests.sketch_refusal.main` | 950,864 | 662.47 | 57,932 |
| `tests.spoil.main` | 106,368 | 8.86 | 20,904 |
| `tests.thread_home.main` | 139,840 | 25.24 | 20,916 |
| `tests.vault_client.first.main` | 144,352 | 13.86 | 20,904 |
| `tests.vault_client.other.main` | 147,520 | 14.41 | 20,904 |
| `tests.vault_client.reader.main` | 73,088 | 4.80 | 20,904 |
| `tests.vault_end.main` | 326,640 | 103.71 | 20,904 |
