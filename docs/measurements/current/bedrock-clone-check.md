# Lookup and clone rights, ns per submission on M5 Max, one Linux vCPU

[Dec 26, combined trial](../bedrock-clone-check.md). Across two boots,
the median G/C ratio was 2.66 over 20 pairs. Successful lookups followed
by a rights decision used 64 stack bytes with G and zero in C. Both
paths stop before reserving a slot.
