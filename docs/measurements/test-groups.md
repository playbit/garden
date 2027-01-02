# Completing and judging a test with descendants

January 1, 2027. Three independent prototypes against `5a29d5a7b`.
The [production decision](../cells_plan.md#24-completing-a-test-group)
combines their findings. No run here tested the combined implementation.

Apple M5 Max Mac17,7, 18 CPUs, Darwin 27.3, 16 KiB host pages.
Virtualization.framework, Garden Linux 7.3.3, 4 KiB guest pages, EL0,
no nesting. Local disposable VMs, other builds active. A and B used
four vCPUs and 2 GiB unless noted. No Pi or hosted runs.

## A. When can the next test start?

Start a group, run 257 children in succession, leave eight children
holding their own Cells with 2 MiB mappings, then exit 37. Immediately
after taking the root result count live descendants independently.
Exclude free and done slots. Reuse the root slot across six incarnations.

| When the owner gets the result | Live descendants across runs |
|---|---|
| Current group stop | 0, 0, 3, 8, 0, 8 |
| Separate pending count, publish after local teardown | 0 in all 6 |
| Follow-up sampling `share.cells` after RAM discard | 0 in all 12 |

Both prototypes recorded all 265 starts each time. A temporary guard in
the follow-up saw no unlock from `CELL_DONE` to RAM discard in those
runs or three concurrency probes. This cannot prove the locking rule.
The independent live count alone cannot detect unfinished local releases.

Two groups ran together. Losing the owner closed a grandchild's writer.
A gift of 4 KiB queued before cancellation remained readable. In 16
cancellation races the start count agreed with Bedrock. An ordinary
child could still send after its parent ended.

In the 4 GiB batch comparison the supervisor's search across 256
incarnations estimated zero children for each of three runs. The
instrumented counts were 257 for churn, one for a timeout with a
surviving child and zero for the following math test. Both workers
returned pass, fail, pass. Remove the search and sweep once scoped
completion works. The exact start count was a test instrument.

## B. What can a zero root exit hide?

Try 80 of 81 candidates from the trial driver, omitting `pair_middle`.
Thirteen asset-dependent starts were refused. All 67 admitted roots
exited zero. This check did not judge output. Of these, 26 started
269 descendants. The console and private counts agreed on two faults,
seven positive exits and 60 stops. Stops varied across repeats. In
three cases the prototype's separate tally was still pending when the
root ended.

- `cell_wait` deliberately got one fault and exits 2, 23, 71, 37,
  255, 41 and 17. `lend` caused the other fault. All other admitted
  tests had zero abnormal descendants.
- A swallowed child or grandchild fault and a swallowed exit 7 each
  survived as one abnormal outcome. A fault followed by 300 successful
  starts in the same slot still counted. A byte counter saturated at
  255 for 260 exits. A subsequent clean run started at zero.
- In `lend`, an extra sibling fault raised the count to two. Substituting
  an unrelated fault for an expected one left the count unchanged.
  Checking the intended child's fault caught its unexpected success.

The prototype used three byte counters and a separate read. The
[verdict](../system.md#judging-a-test) needs one checked total delivered
with the root code. Five alternating pairs of 300 sequential starts and
waits took a median 142.737 ms before (125.847–175.185) and 130.128 ms
after (120.418–180.066). The ranges overlap.

## C. What requires output?

One vCPU, 1 GiB worker, 256 MiB per test, 110 s deadline. Each cold
batch built `actors`, `llm_talk`, `home_link` and `compiler.printers`.
Wall time includes preparation and compilation. Times in seconds.

| Trial | Wall | Guest execution | llm_talk | home_link |
|---|---:|---:|---:|---:|
| Original | 81.136 | 73.336 | 30.545 | 42.760 failed |
| Assertions, first | 50.094 | 43.866 | 1.015 | 42.836 |
| Assertions, repeat | 46.264 | 43.803 | 1.008 | 42.784 |

All four passed both converted runs. The scripted LLM used the real
delivery timeout with 500 ms in the mock alone, down from 30 s. No
model inference was involved. The original `home_link` root exited
zero and printed seven of fourteen required lines. Other cells printed
two peer lines and five vault refusals. Checking those refusals at the
vault and verifying 41 saves each way fixed attribution. The roughly
43 s wait remains unexplained.

A fault with no final newline joined a diagnostic to the next result
and made the whole batch unknown. After separating the records, wrong
sums, a worker exiting 23 after its reply, early expiry, bad link state
and wrong printer output failed individually. Fifty incidental lines
did not change an assertion verdict. A manual inventory found 93
possibly redundant lines across 37 of 62 qualified cases. Each still
needs a check of all consumers before removal.

## Hello controls

Nanoseconds per synchronous round trip and batched operation, one
million operations per mode. Three alternating pairs for A with Hello
embedded, three runs per variant for B. These controls give no evidence
of a production speedup.

| Prototype | Sync before → after, median | Batch before → after, median |
|---|---:|---:|
| A, separate pending count | 2,047 → 1,918 | 11 → 11 |
| B, private counters | 1,538 → 1,553 | 9 → 8 |
