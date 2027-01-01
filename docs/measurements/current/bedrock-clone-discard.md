# Clone and two drops, µs per stream on M5 Max

[Dec 30, bounded stream driver](../bedrock-cap-stream.md). On one
Linux vCPU the median shell with G to C time ratio across 30 pairs
was 1.70 for a RECV clone and 1.78 for a SEND clone with 60 queues
retained. Returning paths use at most 800 stack bytes with G and 416
in C. The [earlier driver](../bedrock-clone-discard.md) constructed
both drop requests inside the timer.
