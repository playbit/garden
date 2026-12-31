# Capability drop through pair teardown, µs per 120 queues on M5 Max

[Dec 30, one Linux vCPU](../bedrock-clone-discard.md#returning-stack-bounds).
Across 30 pairs per case the median shell with G to C time ratio was
1.69 when all 120 queues drained and 1.67 when a dormant receiver kept
60. Returning paths use at most 672 stack bytes with G and 320 in C.
[Dec 29 baseline](../bedrock-close.md).
