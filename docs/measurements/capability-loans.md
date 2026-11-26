# 2026-11-25, capability loans, ring and first mapping

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB native pages. Garden used
Linux 7.3.3 with 4 KiB guest pages, four vCPUs and 2,048 MiB under
Virtualization.framework on physical hardware, with nesting disabled.

Three alternating pairs booted tests/hello from the unchanged image at
dd810c5f and from an image with explicit rights and capability loans.
Each boot completed one million synchronous NOPs, then one million NOPs
in batches of 1,000. The pool reported the first access to one store
block in each boot. All six cells exited successfully.

| Per boot | Before | With loans |
|---|---|---|
| Synchronous, ns per round trip | 24,755 / 39,247 / 25,088 | 26,339 / 25,258 / 25,165 |
| Batched, ns per op | 32 / 34 / 30 | 41 / 32 / 30 |
| First mapping, µs under the supervisor lock | 271 / 230 / 215 | 219 / 228 / 220 |

The synchronous median moved from 25.088 to 25.258 µs. The batched
median stayed at 32 ns. The single-block mapping medians were 230 and
220 µs. The large spread between shared-host boots limits the comparison.
The test does not time loan delivery or compositor startup.

One additional boot of each image ran tests/large with a 128 MiB object.
The mapped object's drop took 3,735 µs before and 4,186 µs after.
Sending it took 883 and 1,238 µs. During those revocations a neighboring
cell completed 104 and 101 round trips for drop, and 22 and 27 for send.
Each receiving cell read back the contents of every page.
