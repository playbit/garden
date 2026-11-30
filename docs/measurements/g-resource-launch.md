# 2026-11-30, G resource launch, tests/hello

[EL0 on the M5 Max](README.md#november-2026-mac-setups).
Three cold incognito boot pairs alternated main’s supervisor at `f7333059`
with the merged supervisor
(SHA-256 `818113155bf10c04e8ccb1c5f8039f0f15dad290601801f0fcf268d129b0abf3`).
The initramfs files differed only in the supervisor they contained. All six
boots used the same kernel, runner, hello binary, boot line and store template.
No other VM for this task ran during the pairs. Each guest measured one
million synchronous NOPs and one million NOPs batched 1,000 per doorbell.

| Pair | Before, synchronous (µs) | After, synchronous (µs) | Before, batched (ns/op) | After, batched (ns/op) |
|---|---:|---:|---:|---:|
| 1 | 25.876 | 26.543 | 33 | 31 |
| 2 | 25.363 | 25.408 | 31 | 30 |
| 3 | 25.285 | 25.084 | 30 | 31 |
| Median | 25.363 | 25.408 | 31 | 31 |

This exercises the existing ring with the revised mapping and start ABI.
Hello has no asset slots. These numbers do not measure filesystem lookup,
hashing, or the cost to start a resource-bearing binary. Three pairs on a shared Mac do not
establish a change in ring performance.
