# Final endpoint teardown, µs per 8,192 pairs on M5 Max

[Dec 27, one Linux vCPU](../bedrock-teardown.md). Across 30 pairs of
samples per case, the median time ratio for the shell with G versus C
was 1.26 with both ends listed and 1.68 with the peer held. Returning
paths use at most 352 stack bytes with G and 192 in C.
