# `tests/hello`, one synchronous NOP / batched NOP

M4 Pro, six alternating pairs without CI. Synchronous 1,060 → 1,054 ns
and batched 5 → 5 ns per operation, medians.

- [Dec 18, fork diagnostics](../fork-delay.md#doorbell-control)

The [scene compatibility checks](../scene-compatibility.md#hello-control)
used an unchanged image under concurrent builds. The smoke boots
measured 1,331 → 4,674 ns synchronous and 7 → 16 ns batched
around the final pairing and replacement series.

The M5 Max scene experiment used the same Bedrock image. Single smoke
boots measured 1,194 → 1,192 ns synchronous and 5 → 5 ns batched.

On the loaded M5 Max, three alternating raw admission pairs measured
1,316 → 1,546 ns synchronous and 8 → 7 ns batched, medians.

- [Dec 18, K4 raw admission](../kvr-admission.md#hello)
- [Dec 18, scene ink control](../scene-ink.md#submission-and-frames)
- [Dec 18, waiting threads](../space-turns.md#doorbell-control)
- [Dec 18, large objects](../space-recount.md#doorbell-control)
- [Dec 17, boot publication removal](../boot-publication-removal.md)

The native select change leaves this C control unchanged. M5 Max smoke
boots under varying VM load measured 1,502 → 5,451 and 2,219 ns synchronous
and 8 → 7 and 10 ns batched.

- [Dec 18, native select](../native-select.md#hello-control)

On the M5 Max with live Cell inspection, medians over three pairs were
1,745 → 1,710 ns synchronous and 9 → 9 ns batched under high host load.

- [Dec 18, live Cell inspection](../live-cells.md#hello-control)

[Dec 18, watched START](../launch-completion.md#hello-control) on the
M5 Max with other builds active. The baseline measured 5,062 ns
synchronous and 8 ns batched. Two subsequent smoke boots measured
2,867 and 1,703 ns synchronous, 14 and 9 ns batched.
