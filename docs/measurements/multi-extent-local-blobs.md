# 2026-12-01, multi-extent local blobs

The large-file test writes 3 GiB and 20 GiB to the same disposable disk,
reboots, reads both files in 2 MiB windows and verifies their hashes.
On arm64 macOS 27.2 with a 2 GiB, four-vCPU guest, the run took
294.4 seconds including independent hashing, both boots and both stopped-disk
verifications. The largest checkpoint had nine dirty 2 MiB blocks (18 MiB).
The supervisor recorded per-slot peaks of seven huge dirty units and four
small dirty units. Small units back block zero on demand.
[Reproduction](../running.md#multi-extent-local-blobs)
