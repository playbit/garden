# Mailbox reachability through discard, µs per 512-endpoint cycle on M5 Max

[Dec 27, one Linux vCPU](../bedrock-mailbox.md#earlier-cases-in-the-same-executable).
Across 30 pairs per case, the median time ratio for the shell with G
versus C was 3.44 to drain the cycle and 2.27 to keep it. Returning
paths use at most 400 stack bytes with G and 224 in C.
