# `tests/hello`, one synchronous NOP / batched NOP

M4 Pro, six alternating pairs. Synchronous 1,169 → 1,162.5 ns and batched
6 → 6 ns per operation, medians. CI was present in 5/6 pairs.

The M5 Max scene experiment used the same Bedrock image. Single smoke
boots measured 1,194 → 1,192 ns synchronous and 5 → 5 ns batched.

On the loaded M5 Max, three alternating raw admission pairs measured
4,539 → 4,833 ns synchronous and 15 → 45 ns batched, medians.

- [Dec 18, K4 raw admission](../kvr-admission.md#hello)
- [Dec 18, scene ink control](../scene-ink.md#submission-and-frames)
- [Dec 18, waiting threads](../space-turns.md#doorbell-control)
- [Dec 18, large objects](../space-recount.md#doorbell-control)
- [Dec 17, boot publication removal](../boot-publication-removal.md)

The native select change leaves this C control unchanged. M5 Max smoke
boots under varying VM load measured 1,502 → 5,451 and 2,219 ns synchronous
and 8 → 7 and 10 ns batched.

- [Dec 18, native select](../native-select.md#hello-control)
