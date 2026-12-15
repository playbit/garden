# 2026-12-14, physical storage admission and K4 retry

[Acceptance](../kvr.md#retry-on-a-change-that-can-help) is a refused
pull resuming on a quiet raw link when a different, still running app
returns reservations. The two-guest results below are from a local
prototype on `850d5158`. The maintained tests cover allocator behavior
and the wakeup protocol independently. The trial transport stays out
of Garden.

**Recommendation.** Preserve the checked physical refusal and an opaque
observation from the allocator. Allow the caller to compare that
observation and arm one coalesced wake. On wake, try ordinary admission.
Keep the transport open for discussion with [K4](https://github.com/playbit/garden/pull/295#issuecomment-7718821076).
The observation belongs to the local device. It conveys no grant,
Space identity, durable generation or guarantee of success.

## Where a writer stops

| Cause | Decision and evidence | Useful next step |
|---|---|---|
| Writer exclusion | A conflicting holder at [writable map](../../bedrock/space.c) gives `SYS_E_BUSY`. | Recheck on a grant change or a new owner binding. |
| Transaction bound | `try_store` tests pending positions in this Space. `commit_check` tests the combined list. Both can return `SYS_E_FULL` at 1,025. | Reduce the transaction or finish earlier work. |
| RAM or descriptors | A missing unit, edit descriptor, window or batch buffer can also give `SYS_E_FULL`. | Address the corresponding resource. The result alone cannot identify RAM versus the transaction limit. |
| Logical limits | [KV](../../lib/kv.c) can give `KV_E_FULL` at the configured capacity. A [selected owner](../../cell/replica.c) can mark quota refusals in ACK.count while accepting other winners. | Let that owner signal a budget change on its current binding. |
| Physical capacity | [store_admit](../../bedrock/store.c) and path reservation call [ostore_reserve_work](../../lib/ostore.c). A checked request can return `SYS_E_DISK_FULL` (−9). | Wait for possible allocator relief. A verified read error stays an I/O error. |

A fresh leaf needs 517 credits plus two contiguous seven-page runs in
**different** 512-page extents. A first edit also needs a record promise
and possibly more pairs for its path. The count check subtracts promised
credits, the reserve and owed metadata from free pages. Finding the runs
is a second check. Even growth can be constrained by the RAM needed for
larger tables. The physical result describes the unsatisfied request on
the current volume. A host write failure has a different failure path.

[space_store](../../bedrock/space.c) already tries bounded local recovery,
including spilling ordinary writes and reclaiming. CREATE, GROW and
COMMIT have [disk_admission](../../bedrock/cell.c). An ordinary fault
has no refusal return. Only checked calls can make use of this protocol.

## Preserve the result through the runtime

- **Direct.** Enable the existing disk report during the synchronous
  [open, feed and finish](../../cell/inventory.c) calls, restoring the
  prior setting before returning to G. The [engine](../../lib/kvts.c)
  may discover an error on input, emit a peer error frame and return
  the local cause only at finish. Close the temporary writer before arming.
- **APPLY.** Enable reporting around default open and [sync_take](../../cell/kv.c),
  including deferred work. Carry −9 in ACK.applied and the observation
  in the trial's unused ACK.bytes on this error only. Leave generation
  zero. The boot owner stays open. KV abort restores logical state and
  keeps previously admitted working blocks. Selected-account policy
  remains separate.
- **Both.** `alloc_room` collapses a failed `kv_host_grow` to
  `KV_E_FULL`. The trial passes checked host errors through and preserves
  the local capacity check. This also changes which errors other checked
  KV clients could see. Audit those clients before adopting it.

## The refusal and the wake

```mermaid
sequenceDiagram
    participant R as Raw replicator
    participant O as Owner
    participant B as Bedrock
    participant P as Pressure cell
    R->>O: APPLY 1,000 incoming entries
    O->>B: Prepare block
    B-->>O: Disk full at observation 41
    P->>B: Discard prepared blocks while staying live
    Note over B: Observation advances to 42
    O-->>R: ACK with applied −9 and observation 41
    R->>B: Compare 41 and arm
    B-->>R: Already changed, deliver once
    R->>O: Retry when granted a turn
```

The numbers illustrate a release during ACK delivery. The prototype
samples at the failed
admission **before** a reclamation batch can drop the lock. A further
failed attempt takes a new sample. No need to keep a temporary handle
open until the wait. Compare and arm under the same lock. A prior change
sets pending immediately. A later change finds the interest before
unlock. Take the interest once and retain pending until the completion
queue has room. A queued event satisfies WAIT. The trial scans cells on a
changed counter and multiplexes the wake onto a spare bit in the G
revision channel, reducing its trial limit to 63. This is test plumbing.

A possible release includes a returned promise or physical range,
unused flush debt, growth, unpinning retired storage or actual frees
at flush end. Walking an object can put pages on a release list.
The walk alone cannot give those pages to another writer. A change
may be too small, transient or already spent. Recheck the allocator.

**Why the failed attempt cannot wake itself.** A failed pair search
returns its provisional pages silently. Failure to reserve an upper
path cancels the speculative leaf in the same critical section. Neither
advances the observation for that refund. A direct merge can also own
real reservations across calls. Let D be its observation, B the counter
just before dropping its exact disposable write handle and A the counter
afterwards. While serialized, replace D with A only if D equals B.

- With only its own refund, D equals B and the corrected D equals A.
  The compare parks. Repeating the same attempt cannot supply its own
  next wake. Other callers can still see the refund.
- With earlier independent relief, D differs from B and stays stale.
  A release after close also leaves a mismatch or fires the arm.
  Sampling unconditionally after close would lose the first case of
  independent relief. This argument assumes no counter wrap.

The proof covers one direct grant and one active pull, or an owner
that retains its grants. It does not establish fairness between
different failing writers or generalize cleanup to arbitrary multi-Space
aborts. A production interface must delimit caller cleanup explicitly,
ignore stale or untrusted ACKs, handle replacement and cancellation,
and bound fan-out. A raw numeric device counter would also expose
activity to observers. Avoid committing the trial slot, counter encoding
or spare revision bit to an ABI.

## Maintained tests

Run the allocator tests with the sanitized store model on Apple silicon.
The protocol model needs only Python 3.

```sh
gmake _build/ostoretest
_build/ostoretest
python3 tests/admission.py
```

The [protocol model](../../tests/admission.py) checks 1,944 schedules with zero to
two independent releases in each gap around cleanup, result or ACK, arming,
WAIT and draining an initially full or empty queue. Negative controls lose
a wake by sampling late and wake on a refund by counting it blindly.
The model assumes serialized compare-and-arm and a single outstanding
refusal. It cannot establish delivery by a particular implementation.

The [store tests](../../lib/test/ostore_test.c) exercise actual reservations.

- `fragmented_admission` breaks node-sized runs outside one extent
  on a synthetic bitmap. Each of 1,000 failed searches leaves free,
  temporary and promised counts unchanged. Returning a pair and
  spending the same number of pages as credits admits the request at
  unchanged net capacity. The local prototype also checked that no
  failed search advanced its observation.
- `flush_admission` deletes and walks a real whole block. The request
  stays one page short through device sync. Flush end releases exactly
  the retired pages. Retry succeeds and the store verifies.
- `private_full` exhausts the device while a reader holds a retired
  block across flush. Last unpin alone returns the block and admits a
  previously refused rewrite.

## Two-guest observations on the prototype

The [two-guest workload](../../tests/kvr.py) uses two 256 MiB disks.
The prototype disables exit-driven retry. Both pressure cells first
exercise relief between refusal and arm, then retake the spare grant.
Each sleeps to one deadline to discard reservations on its private
Space, leaving both cell and Space live. Only the stimulus uses a timer.
The replicators wait for events. The relay requires idle intervals
before and after recovery and checks which socket resumes first.

| Run | First release, follower | Second release, leader |
|---|---|---|
| Original rows, full pressure | Direct pull of 2,010 rows | Owner applies 1,000 rows |
| One spare and larger third boot | Owner applies 1,000 rows | Direct pull of 2,010 rows after returning its partial reservation |

The follower repeats CHANGED for a known, unchanged root to request a
turn. The leader grants it even while its own pull is blocked. Each
side saw one physical refusal and one retry. The owner still had 2,010
rows after refusal and reached 3,010. Each disk reopened and reached
3,020 with ten more writes. No pressure cell exit, link replacement,
unrelated round or retry poll was needed.

These are progress checks on the M5 Max, macOS 27.2, 16 KiB host pages,
Linux 7.3.3, 4 KiB guest pages, 2 GiB and four vCPUs per VM, EL0 without
nesting. No Pi test or performance conclusion. A single Hello boot on
the ordinary build measured 2,018 ns synchronous and 8 ns batched.
Two packaged boots measured 2,299 and 2,628 ns synchronous and 7 ns
batched on the shared host.
A separate checked `spacedirt` run refused position 1,025 and the
oversized combined commit without recording a disk refusal.
`kvrowner` retained the child capacity error. The trial did not inject
a host RAM allocation failure.

On a busy host, the CLI twice received HALT and timed out waiting for
the Mac process to exit. The local harness waited up to 30 extra seconds
for that process only after checking both the acknowledgement and the
guest halt line. This happened after the link checks.
