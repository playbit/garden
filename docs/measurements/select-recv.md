# 2026-12-13, G select operation results, Hello control

Apple M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3 with
4 KiB pages under Virtualization.framework, four vCPUs, 2,048 MiB,
EL0 cells and nesting off.

Five alternating pairs of headless boots on a shared Mac. Each pair ran
a control image built from `d575165b` with just init, Source and Hello,
then the full image with ordinary select results, optional operands and
migrated callers. Bedrock and Hello were byte-identical across the two
images. Each boot used a fresh store clone. All ten finished.

| `tests/hello`, ns per NOP | Before, median (range) | After, median (range) |
|---|---:|---:|
| Synchronous | 1,411 (1,238–1,464) | 1,362 (1,269–1,985) |
| Batched | 7 (7–8) | 7 (7–7) |

Each boot ran one million synchronous NOPs and one million batched NOPs,
1,000 per doorbell. The ranges overlap. Hello is a C control. The
[receive test](../../src/tests/select_recv.g) exercises the G scheduler.

## Dec 14, integrated runtime

On the same Mac and guest configuration, five alternating pairs of
headless boots after integrating the deadline and promotion changes and
removing the local drain wait. Each pair started with `dc6ef519` built
with its C programs, followed by the full image with G select results.
Bedrock and Hello were byte-identical. Each boot used a fresh store
clone and the same NOP counts as above. All ten exited successfully.

| `tests/hello`, ns per NOP | Before, median (range) | After, median (range) |
|---|---:|---:|
| Synchronous | 1,319 (1,293–1,368) | 1,338 (1,314–1,443) |
| Batched | 7 (6–8) | 7 (7–8) |

A separate desktop boot was compiling during these runs. The ranges
overlap. The [lending test](../../src/tests/lend.g) exercises the G
path for failed offers and retries after draining a local buffer.

## Dec 14, direct receive

After merging the queued-message scheduler, five alternating pairs of
full images on the same Mac and guest configuration. Each pair ran
`f6e628c5` followed by the change to receive a queued message directly
into a select binding. The NOP counts were unchanged. All ten headless
boots on fresh store clones finished.

| `tests/hello`, ns per NOP | Before, median (range) | After, median (range) |
|---|---:|---:|
| Synchronous | 1,049 (1,046–1,062) | 1,047 (1,042–1,058) |
| Batched | 5 (5–5) | 5 (5–5) |

The ranges overlap. [Queued wait](../../src/tests/queued_wait.g) exercises
the saved and queued messages when no stash fits.
