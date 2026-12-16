# 2026-12-15, Space freeze, COMMIT stack and Hello

[Step 7c.2](../persistent-memory.md#bedrock-publication-and-cell-completion)
against main `cecd175d` with #328 and #333. Shared Apple M5 Max, macOS
27.2 and 16 KiB host pages. Headless Virtualization.framework with four
vCPUs, 2 GiB RAM, Garden Linux 7.3.3 and 4 KiB guest pages. EL0 cells
without nesting. Each boot used a fresh incognito disk.

## Serving thread stack

Link the regular AArch64 objects with a temporary
`--wrap=space_op_commit` probe. At each entry use `bedrock_thread()` to
select the serving slot. Fill from the low address of its 65,536-byte
stack up to SP with 0xa5. Immediately after return, scan from the low
address to the first changed byte. Measure from the stack top to that
byte, including the callers, the 48-byte wrapper and any nested calls
during COMMIT. The wrapper was absent from the timing runs.

One boot per row and image. Report the greatest observed depth in
bytes. Untouched stack space and unexercised paths can escape this
measurement. It gives no worst-case bound.

| Guest workload | Main | 7c.2 |
|---|---:|---:|
| `dirty`, 600 huge edits and groups of 64 Spaces | 4,288 | 3,984 |
| Two `spacedirt` cells, 1,024 blocks and a pinned reader | 3,712 | 3,984 |
| `spacediscard`, range discard and overwrite | 4,448 | 4,384 |

Below the wrapper the largest observed depth rose from 3,056 to 3,904
bytes. The linked `space_commit_decide` frame grew from 272 to 1,568
bytes. Moving the disk retry inside COMMIT also let Clang tail-call
`space_op_commit` from `dispatch`, releasing 912 bytes before entry.
Both the instrumented and ordinary images show that change in
`llvm-objdump -d`.

The attempt keeps up to 640 bytes of handles and a 664-byte set
descriptor on the stack. The shared publisher and store plan still
occupy 664 and 5,152 bytes. Neither the cursor nor the stack grows
with the number of dirty blocks.

## Hello

Four pairs in one sitting, starting with main and reversing order each
pair. The same `_build/tests/hello.bin` timed a million synchronous
NOPs and a million batched NOPs, 1,000 per doorbell. Values in pair
order are ns per operation. Separate smoke boots are excluded.

| Image | Synchronous | Median | Batched | Median |
|---|---|---:|---|---:|
| Main | 1807, 1840, 1707, 2279 | 1,823.5 | 8, 9, 8, 9 | 8.5 |
| 7c.2 | 1623, 1495, 1715, 1822 | 1,669 | 7, 9, 9, 8 | 8.5 |

The host was shared with other builds. Hello measures the doorbell
path. It says little about publication costs or progress between edits.
