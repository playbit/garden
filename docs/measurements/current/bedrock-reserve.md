# Clone through slot reservation, ns per submission on M5 Max, one Linux vCPU

[Dec 26, isolated reservation](../bedrock-reserve.md). Across 30 pairs
per case, the median G/C ratio was 2.72 with a free slot, 1.87 when the
machine refused and 1.00 for growth. These times include lookup and
rights checks. The shell and G used at most 144 stack bytes and C 176.

[Dec 28, stack check](../bedrock-frames.md). The reclaim check grew
to 48 bytes. The overall bounds are unchanged.
