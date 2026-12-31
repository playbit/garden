# Clone and two drops, µs per stream on M5 Max

[Dec 30, one Linux vCPU](../bedrock-clone-discard.md). Across 30 pairs
per case the median shell with G to C time ratio was 1.66 for a RECV
clone and 1.64 for a SEND clone with 60 queues retained. Returning paths
use at most 704 stack bytes with G and 352 in C.
