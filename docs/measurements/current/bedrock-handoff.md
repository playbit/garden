# Mailbox reachability through discard, µs per 512-endpoint cycle on M5 Max

[Dec 28, one Linux vCPU](../bedrock-sweep.md#queue-only-handoff).
Across 30 pairs per case, the median time ratio for the shell with G
versus C was 3.42 to drain the cycle and 2.30 to keep it. Returning
paths use at most 400 stack bytes with G and 224 in C.
