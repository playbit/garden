# Capability lookup, ns per lookup on M5 Max, one Linux vCPU

[Dec 25, isolated native G and C](../bedrock-lookup.md). Across two
boots the C shell and G took 3.48 times as long as C at the median of
20 pairs. Lookup used 64 stack bytes with G and zero in C. The timers
include the table reads and exclude locking and ring traffic.
