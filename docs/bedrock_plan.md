# Checking Bedrock and moving policy to cells

Keep the code reachable from cell input small. The [C core](project.md#the-bedrock-core)
runs in the guest and in Mac tests of capabilities, ring operations,
mailbox delivery and mappings. Lean covers one decision inside `CAP_CLONE`.
The starter already chooses a root's data.

**Next, [model the state behind a clone](#a6-model-the-operation-stream).**
[Moving policy](#track-b-what-leaves-bedrock) needs measurements.
[Moving Bedrock to G](#track-c-the-core-in-g) has isolated trials for
[clone rights](#a-freestanding-rights-check), [lookup](#bounded-capability-lookup),
[the two together](#lookup-and-clone-rights-together),
[slot reservation](#reserving-one-clone-slot),
[Space clone admission](#space-clone-admission),
[installation and charging](#clone-installation-and-charging),
[drop and uncharging](#capability-drop-and-uncharging),
[final object release](#final-object-release),
[bounded mailbox discard](#bounded-mailbox-discard),
[bounded mailbox reachability](#bounded-mailbox-reachability),
[the two together](#from-reachability-to-discard),
[bounded mailbox unbinding](#bounded-mailbox-unbinding),
[final endpoint pair teardown](#final-endpoint-pair-teardown),
[all three discard passes](#discard-unbinding-and-pair-teardown-together),
[reachability through pair teardown](#reachability-through-pair-teardown),
[capability drop through pair teardown](#capability-drop-through-pair-teardown),
[clone through pair teardown](#clone-through-pair-teardown) and
[bounded clone and drop streams](#bounded-clone-and-drop-streams).

## Track A. The core under test

The step names below are used in the [Makefile](../Makefile), tests and
measurements. [Run or replay the tests](running.md#tests-by-subsystem) ·
[Run the Lean checks](running.md#bedrock-conformance-and-proofs)

| Built | What to check | Evidence |
|---|---|---|
| A0 | `gmake bedrock-reachable` counts function lines reachable from doorbells and faults, including calls into the shell. [Counting rules](../tools/bedrock-reachable.py) | [Baseline](measurements/sv-host-seam.md#reachability-baseline) · [After A2](measurements/sv-a2-ring-bytes.md#reachable-lines) |
| A1 | [Capability streams](../bedrock/test/cap_test.c) check generations, rights, object counts, receiver lists and charges. Keep the four-byte records and answer hashes for replay. | [G trial](#c0-a-trial-of-the-capability-table-in-g) |
| A2 | [Ring streams](../bedrock/test/ring_test.c) drive production `cell_step` with submissions, faults and exits. No cell input may trip a core invariant. | [Coverage, planted bugs and fuzzing at A2](measurements/sv-a2-ring-bytes.md#the-host-tests) |
| A3 | The mailbox trace compares [delivery](mailbox.md), moved handles, credits and completions with an independent history after each operation. | [Extraction](measurements/sv-a3-mailbox.md) · [Rotation](measurements/sv-mailbox-cursor.md) · [Offers](measurements/sv-mailbox-offers.md) · [Close](measurements/sv-mailbox-close.md) |
| A4 | Check [task grants](m1.md#14-task-mappings) through revocation, eviction, exit and slot reuse. Exercise [flush waits and hand-offs](m3.md) across lock releases. | [Memory](measurements/sv-a4-volatile.md) · [Spaces](measurements/sv-a4-space.md) · [RAM](measurements/sv-a4-ram.md) · [Scheduling](measurements/sv-a4-schedule.md) |
| A5 | Optional fuzzing and [Lean conformance](running.md#bedrock-conformance-and-proofs) use the ring harness. The ordinary build needs neither tool. | [Clone change](measurements/sv-a5-clone.md) |

Extracting code for tests must preserve the [ABI](../cell/sys.h), cell
authority and operation cost. [Paired Hello runs](measurements/README.md#adding-an-entry)
measure the common doorbell path. Measure the affected operation separately.

The A0 build check could be stricter. Consolidating the host declarations
in [`host.h`](../bedrock/host.h) would let the check omit whole shell headers.

### A6. Model the operation stream

Today the [Lean rule](../bedrock/spec/Clone.lean) takes the source rights
from the trace. The proofs cover attenuation and transitivity of the
rights decision. For example, a Space with READ and DUPLICATE permits a
SNAPSHOT clone. [Bedrock](../bedrock/cell.c) can still refuse it if the
cell has no room for another Space capability.

```mermaid
flowchart LR
  H[Look up Space handle] --> R[Check SNAPSHOT rights]
  R -->|Allowed| S[Reserve slot]
  S --> B{Room in share?}
  B -->|Yes| I[Install and charge handle]
  B -->|No| F[SYS_E_FULL]
  R -->|Kind, held rights, request| L[Lean rule]
  L -->|Expected| C[Compare]
  R -->|Actual| C
```

- Derive rights from model state. Check lookup, reservation, charges,
  installation, refusals and the resulting handle. Extend to one transition per operation
  across A1–A4 using the implementation's integer widths.
- Prove for any number of cells and slots that clones and moves cannot
  increase [authority](mailbox.md#5-handle-rights-moves-and-loans), counts
  are conserved, grants obey isolation initially and after every transition,
  and no message is taken twice.
- Compare answers on the same streams as the core, including fuzzer inputs.
  Require an independent reader to compare every model change with the
  implementation. Review rule changes against the model even when
  [CI](../.github/workflows/conform.yml) passes. Streams can miss differences.

Proofs of the rules survive a change of implementation language. For C,
use sanitizers and fuzzing. Open decisions include whether to add a C
checker, whether future proofs should live alongside the [pinned model](../bedrock/spec/)
and where to schedule occasional fuzz runs.

## Track B. What leaves Bedrock

**B1 is built.** The starter supplies data grants. A printed name alone
confers no access. See [root admission and assets](m6.md#5-cells-at-run-time),
[child identity](mailbox.md#6-cell_fork-and-the-cell-object),
[writer exclusion](kv.md#5-the-runtime-and-the-embedders) and
[ownership, birth and pre-owner tables](store.md#object-0-the-records).
[Guest checks](../tests/start/check.py) · [Start timings](measurements/sv-b1-start-grants.md) ·
[Writer checks](measurements/sv-b1-store-writer.md)

Consider moving only policy or formats reachable from cell input.
Keep isolation in Bedrock and boot-only setup outside the core. Each
move needs a design note naming who holds authority and measurements of
the added messages. The [early EL0 round trip](measurements/el0-cells.md) predates the
[synchronous doorbell](measurements/sync-doorbell.md). Batching changes
the cost.

- **B2. Clipboard framing.** Try moving [device framing](clipboard.md#mac-transport)
  to the clipboard cell. Preserve session rights and leave the port in Bedrock.
- **B3. Test facilities.** Try moving [PNG dumps and frame hashes](../bedrock/display.c)
  to a cell using [display inspection](../bedrock/inspect.c). Drive
  [scripted input](../bedrock/input_script.c) from G with `select` and `until`.
- **B4. Store placement.** Bedrock reads the [boot space](store.md#the-boot-space)
  before any cell runs. With a [foundation-supplied first cell](source_plan.md#separating-the-root-from-the-foundation),
  test starting that cell before resolving a root. Can the trusted
  starter own selection and durable attempt counting? Determine what
  Bedrock must validate in replies from a store cell. Measure first access
  and commit through the cell. Keep the [store interface](../bedrock/store.h)
  under A4 and the [power-cut and recovery tests](../lib/test/ostore_test.c).
- **B5. Keep host calls in Bedrock.** Ports, UDP, time, input, display
  ticks and GPU ring setup need them.

## Track C. The core in G

[A9](lang_plan.md#a9-developing-garden-in-garden) includes both the core
and the shell. Start with one decision in ordinary G. Replay the same
streams against C, G and the model. Compare refusals, resulting state,
bounded memory use and cost. Show that no cell input can trigger a trap.
A trap here ends the instance.

Before putting G on the live path, demonstrate bounded stacks independent
of cell faults, Bedrock's threading and synchronization requirements,
and a way to call the shell without relying on a running cell. Use a
concrete [host operation](../bedrock/host.h) to establish what the shell
needs from G. Test recovery from a failed Bedrock revision on the device
before replacing the working one. Check the [actual running pair](machines_plan.md#upgrading-a-foundation)
after handoff and after a failed trial.

### C0. A trial of the capability table in G

The trial closed without merging. The [historical investigation](historical/sv-capability-trial.md)
records the subset, proof limits and reproduction steps. The [paired
timings](measurements/sv-c0-cap-pair.md) include ring traffic only for C.

### A freestanding rights check

The [G decision](../bedrock/test/clone.g) covers the same part of
`CAP_CLONE` as [Lean](../bedrock/spec/Clone.lean). Run the
[comparison](running.md#bedrock-conformance-and-proofs) on the Mac.
Only test executables link this object. The live core still uses C.
[Paired timings and frame sizes](measurements/bedrock-clone.md)

```mermaid
flowchart TD
  A["clone.g + test root"] -->|Checked operations| B["Native G compiler in a disposable cell"]
  B -->|One ARM64 ELF function| T["Standalone Linux test"]
  R["Ring test"] -->|Clone decisions| L["Lean"]
  R -->|Same trace| T
  T -->|"Space, READ + DUPLICATE, SNAPSHOT"| C["C clone_rights"]
  T -->|"Same three scalars"| G["G g_clone_rights"]
  G -->|0| D["Compare result and unchanged state"]
  C -->|0| D
  D -->|Diagnostic| H["Shell print_str and print_i64"]
```

The compiler runs at build time. The [test driver](../src/tests/compiler.g)
lowers the ordinary function reached by a disposable root. It never emits
that root or binds the app support routines. The [test shell](../bedrock/test/clone.c)
runs alone under Linux with Bedrock's entry and console code. It passes
kind in `w0`, zero-extended held rights in `x1`, the full request in `x2`
and takes a signed result in `x0`. Only the shell prints. No pointer
crosses this call.

The C caller widens the 32-bit mask. [SSA conversion](../src/sys/compiler/ssa.g)
currently emits an overflow check even for unsigned widening. For scalar leaves
the test driver rejects any trap block, reference needing relocation or
frame over 64 bytes. That limit is for this leaf alone. It says nothing about the
remaining space on a live service thread's 64 KiB stack.

For example, a Space with READ and DUPLICATE can grant SNAPSHOT. Adding
bit 63 to that request gives `SYS_E_RIGHTS` (−6). Both results leave
the source and submission alone. A zero request is already `SYS_E_INVALID`
at dispatch. The leaf would deny it if called directly. Lookup, reservation,
accounting and installation stay outside the decision.

### Bounded capability lookup

The [second executable](../bedrock/test/lookup.c) compares two G
functions and their C caller with the production [cap_lookup](../bedrock/cap.c).
Only the caller touches Bedrock storage. The live lookup stays in C.
[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Lookup timings and stack](measurements/bedrock-lookup.md)

```mermaid
flowchart TD
  H["Handle for slot 3, generation 7"] --> I["G checks handle and table bounds"]
  I -->|Invalid| N["Return NULL"]
  I -->|3| S["Shell reads slot 3"]
  S -->|"Generation 7, active, Memory"| M["G checks generation, dormancy and kind"]
  M -->|Match| P["Return slot 3"]
  M -->|Stale or wrong kind| N
```

1. [lookup_index](../bedrock/test/lookup_index.g) takes the full handle
   and the table's exclusive upper bound, both unsigned 64-bit values.
   Bit 63, a zero generation, slot zero and indices outside the table
   return zero before a slot load.
2. The shell checks the returned index against the handle and bound.
   It reads one slot and extracts the handle generation with
   `SYS_HANDLE_GENERATION`. Even constant shifts currently lower to a
   checked operation with a trap block in G. The shell reads an object
   kind only for a matching, active slot and a specific requested kind.
   A free slot's object field is a free-list link.
3. [lookup_match](../bedrock/test/lookup_match.g) takes both 64-bit
   generations and three 32-bit values for dormancy, actual kind and
   requested kind. It requires equal generations and an active slot.
   Requested kind zero accepts any kind. Only a return value of one
   gives the caller the slot. Zero gives `NULL`.

The test checks the exact slot or refusal against the fixture and C,
then compares table, slot and object bytes with their starting values.
It sweeps every index at three table sizes. The expected answers for
lookup come from the fixture. Lean still covers only clone rights.

Both calls run on one thread. A live caller would have to keep the
Bedrock lock through both calls and use of the slot. A release would
require a fresh lookup. Direct table access in G still needs a bounded
borrow with a known layout and lifetime, and bounds failures that return
without a trap. Calling the shell from G needs explicit imports and a
stack bound across the call chain. The trials leave cell authority unchanged.

### Lookup and clone rights together

The [combined trial](../bedrock/test/clone_check.c) starts with a
`CAP_CLONE` submission and stops before `cell_cap_reserve`. The C path
calls production `cap_lookup`, `object_at` and `clone_rights`. The other
path calls the same two G lookup functions as the lookup trial, with
requested kind zero. Only on a match does the shell read the object kind
and pass it, the slot's rights and the full request to G. No pointer
crosses into G.

```mermaid
flowchart TD
  S["CAP_CLONE · slot 3, generation 7 · SNAPSHOT"] --> V["Shell checks flags and arguments"]
  V -->|Valid| L["G checks index, generation and dormancy"]
  V -->|Malformed| I["SYS_E_INVALID"]
  L -->|Missing or stale| I
  L -->|"Space · READ + DUPLICATE"| R["G checks all 64 request bits"]
  R -->|SNAPSHOT| A["Compare source and rights before reservation"]
  R -->|"SNAPSHOT plus bit 63"| D["SYS_E_RIGHTS"]
```

Both paths use the shell's check for flags, unused arguments and a
nonzero request. On success the trial compares the source slot, kind
and narrowed rights. Zero means the request may proceed to reservation.
It promises no new handle. A refusal leaves the output empty. Neither
path allocates, charges a share or changes the table.

The [ring trace](running.md#bedrock-conformance-and-proofs) starts
after lookup. The trial gives each row a synthetic handle and also
tries a stale generation. Lean checks the rights answers for the
original rows. The fixture supplies the expected invalid cases.
It also reuses slot 3 for a Clipboard and checks that only the new
handle can clone WRITE. The single thread keeps the source stable
from lookup through the decision. Reservation, installation and any
lock release remain outside the trial.

[Combined timings and stack](measurements/bedrock-clone-check.md)

### Reserving one clone slot

The [reservation trial](../bedrock/test/reserve.c) takes the combined
check one step further. After the source and rights pass, the reference
calls `cell_cap_reserve(c, 1)`. The other path asks
[G](../bedrock/test/clone_reserve.g) for the next action. A successful
reservation guarantees at least one free slot. It leaves the head on
the free list and the next generation unchanged.

```mermaid
flowchart TD
  A["Clone passed lookup and rights"] --> B["G checks free count and table size"]
  B -->|Free slot| R["Ready · no slot consumed"]
  B -->|Index limit| F["SYS_E_FULL"]
  B -->|"128 slots, none free"| S["Shell checks the charged share"]
  S -->|Fits| M["G requests a machine memory check"]
  S -->|Denied| F
  M -->|Denied| F
  M -->|Fits| G["G authorizes growth by 128 slots"]
  G --> C["Shell grows the table and charges the share"]
  C --> R
```

The shell passes the free count and table size as two unsigned 32-bit
values. The two signed answers start at −1 for unasked, then become
zero for no or one for yes. G can ask first for the share check and
then for the machine check. The shell calls G at most three times.
Order matters because `cell_share_fits` can reclaim idle stack aliases
and `room_has` can recount. An index, share or machine refusal increments
the corresponding counter and returns `SYS_E_FULL`.

On G's growth decision the shell uses production `cap_table_grow` and
`share_add`. One step adds 128 slots and receiver records, charging
13 KiB to the payer and updating what its ancestors count. The caller
and payer occupy different slots in the fixture. A separate prediction
of both free lists and charges checks the resulting bytes on each path.

The trial owns its storage on one thread. It supplies a fixed machine
memory answer. A live caller must keep the Bedrock lock through
the grant.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-reserve.md)

### Space clone admission

The [same executable](../bedrock/test/reserve.c) also compares a longer
prefix of `op_cap_clone`. After reservation, C calls `share_room` for a
Space. [G](../bedrock/test/clone_admit.g) takes the object kind and three
unsigned 64-bit values. A zero cost asks G whether the shell needs to
read the budget. Other kinds pass immediately.

For a Space the shell supplies `objects_charge(1)`, including side tables,
`share_chain_left` starting at the payer, and the payer's stack page count.
G admits a cost equal to or below the remaining bytes. On a shortfall
it returns `SYS_E_FULL` unless the payer has stack aliases. In that case
it asks the shell to run the ordinary `share_room` check, which can
reclaim idle aliases. The fixture covers a busy owner that cannot yield
a page. It never unmaps a stack.

```mermaid
flowchart TD
  A["Reserve a slot for SNAPSHOT"] -->|"Grow by 128 slots"| B["Charge 13 KiB to the payer and its ancestors"]
  B --> C["G asks for the Space budget"]
  C --> D["Shell returns object cost and least room in the chain"]
  D -->|"Parent one byte short, no stack aliases"| E["G returns SYS_E_FULL"]
  E --> F["Keep the table and its charge · no grant"]
  F -->|"Retry with a free slot"| C
```

This comparison stops at admission. The grant reaches the caller only
on success, before installing the handle or paying for the capability.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-admit.md)

### Clone installation and charging

The [fourth trial](../bedrock/test/reserve.c) now goes through the
return from `op_cap_clone`. That production operation is the C reference.
After the same lookup, rights, reservation and admission checks, the
shell passes [G](../bedrock/test/clone_install.g) a reference to a private
64-byte record, the source object index and the granted rights. No
pointer to Bedrock storage goes in the record.

```mermaid
flowchart TD
  A["SNAPSHOT admitted · slot 127 free"] --> B["Shell copies head and counts into 64 bytes"]
  B --> C["G consumes slot 127 and advances generation"]
  C --> D["G adds a hold, a snapshot hold and a Space charge"]
  D -->|"Handle written last"| E["Shell installs slot and updates ancestors"]
  D -->|"Checked increment fails"| F["Discard record and stop the trial"]
  E --> H["Compare handle and fixture with C"]
```

G takes the free-list head, forms the handle and advances the 47-bit
generation, wrapping to one. It records the object and rights, adds a
hold and counts SNAPSHOT, SEND and RECV where applicable. Only a Space
sets the slot's charge bit and adds one to the payer's object count.
The shell checks the completed handle and grant, writes the slot and
counts, calls the usual endpoint and holder hooks and adds the object
cost to each ancestor. The same lock must cover all of this in Bedrock.

The [test compiler driver](../src/tests/compiler.g) checks the reference
type, field widths and offsets. Both record functions return on a failed
arithmetic guard without calling a cell trap handler. Installation writes
the handle last. A zero handle after admission is a broken invariant, so the
shell discards the record and stops the trial. A refused request never
reaches the installer. Table growth already paid for stays in place.

Tests include an existing Channel receiver record, uncharged Memory,
Space READ and SNAPSHOT, the largest handle, and two charges across
generation wrap followed by refusal with a free slot. The trial has
one writer and no devices. The live path stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-install.md)

### Capability drop and uncharging

The [fourth trial](../bedrock/test/reserve.c) follows a successful clone
with a drop and another clone. `CAP_DROP` uses `cap_lookup_reserved`.
A dormant lender can give up its reservation even though ordinary
lookup refuses to use it. Invalid flags, extra arguments and stale
handles return `SYS_E_INVALID` before any accounting changes.

```mermaid
flowchart TD
  A["Drop SNAPSHOT at slot 127"] --> B["Check reserved handle and generation"]
  B -->|Stale| C["SYS_E_INVALID · no change"]
  B -->|Match| D["G refunds one charge and releases the snapshot hold"]
  D --> E["G returns 127 as the free head and retires the generation"]
  E --> F["Shell clears the slot and updates the share chain"]
  F --> G["Clone into 127 with a new generation"]
  G -->|"Drop old handle"| C
```

The C reference calls `cap_uncharge`, `cap_drop` and `object_release`.
[G](../bedrock/test/cap_drop.g) works on a private 64-byte record as in
installation. It refunds one object only for a charged slot, preserving
the objects that pay for queues. It links the old free head behind the
retired index, updates holds, writers and Channel counts, and reports
which directions just closed. The table's next generation stays put.
G writes the retired generation last. A failed check leaves that word
zero, so the shell stops the trial without copying a partial result.

The shell detaches the receiver record or cancels a dormant reservation,
returns the charge up the share chain and clears the slot. A share that
now holds nothing leaves its parent. The test compares the close mask
and resulting bytes before any queue discard or object teardown. The
fixture has no mappings, pending sends or revisions, borrower claims
or waiting return notices. The live close path stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-drop.md)

### Final object release

The [fifth trial](../bedrock/test/release.c) starts with the remaining
hold counts after drop. Its C reference checks `object_unheld` and calls
`object_free` or `endpoint_pair_free`. It covers Bedrock-owned Space
entries, unbound Memory and Channel pairs after queue discard.

```mermaid
flowchart LR
  A["Drop leaves endpoint 63 unheld"] --> B{"G checks both ends"}
  B -->|Peer 64 still held| C["Keep both entries"]
  B -->|Both unheld and drained| D["Refund reservations and free 64 then 63"]
  D --> E["Compare table and charges with C"]
```

The shell passes [G](../bedrock/test/object_release.g) an index and
a private 80-byte record. G keeps a held entry or pair. Otherwise it
sets the free bit, lowers the search hint if needed, decrements the
live count and returns object, byte and queue charges. The result
word is written last. Zero means a bad record or a failed arithmetic
check. For a pair, the shell carries the updated counts and any shared
bitmap word into the second call. If that call fails, both entries
and their charges stay as they were.

The shell clears entries, updates ancestors and clamps the outstanding
queue backing estimate. It clears small Memory through `pool_give` and
records the deferred unmap of a large extent. Actual unmapping, bound
objects, Space notifications and mailbox worklists remain outside these
single-release cases. Live Bedrock still uses C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-release.md)

### Bounded mailbox discard

The [sixth trial](../bedrock/test/discard.c) first runs with a list of
Channel endpoints whose queues can no longer be taken. Its C reference
follows the first loop of [`mailbox_discard`](../bedrock/mailbox.c)
through `discard_caps`, using Bedrock’s FIFO, share and object operations.
It stops before unbinding and final pair release.

```mermaid
flowchart LR
  A["Drain endpoint 2"] --> B["Tell pending sender CLOSED"]
  B --> C["Release the last RECV on 4"]
  C --> D["Add 4 to the worklist"]
  D --> E["Finish the FIFO on 2"]
  E --> F["Drain 4"]
```

The shell passes [G](../bedrock/test/mailbox_discard.g) a private
64-byte record, I/O index, attachment kind and rights, and message
payer. G returns one action at a time. It takes the last listed endpoint
and clears a pending send before releasing attachments in order. A
charged Space returns one object to the payer. Losing the last RECV
lists another endpoint unless already marked. Only after all attachments
does G advance the FIFO head and clear the I/O bit. An index above a
shrunken reservation can still be live. The bound is `io_top`.

The fixture has 512 receiving endpoints. Each starts and finishes once.
Each of its 16 messages takes at most one notice, eight releases and
one pop. Including the final stop, the shell allows at most 82,945
calls without recursion. A zero action stops the trial before applying
that step. Earlier steps are not rolled back.

These cases record pending CLOSED and loan return requests before cell
lookup. They also record the end of each FIFO and exercise RECV attachments
and Memory and Space grants with another holder. Reachability, cell
wakeups, actual loan delivery, device callbacks and the later teardown
passes stay outside the comparison. The live path stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-discard.md)

### Bounded mailbox reachability

The [seventh trial](../bedrock/test/reach.c) compares the step before
discard with [`reach_unreached`](../bedrock/cap.c). When a cell ends,
two queues can still hold each other’s last RECV. Counting holders alone
would keep both alive even when no cell can take either message.

```mermaid
flowchart LR
  A["Table holds RECV on 2"] --> B["Mark 2"]
  B --> C["Queue 2 carries RECV on 4"]
  C --> D["Mark 4"]
  E["6 and 8 hold each other's RECV"] --> F["No path from a root"]
  F --> G["Return 6 and 8 for discard"]
```

[G](../bedrock/test/mailbox_reach.g) scans the object table for Channel
endpoints with a receiver record or a dormant reservation. Each becomes
a root. In discovery order it follows RECV grants in queued messages,
including pending sends. Each newly marked endpoint joins the list once.
A queued SEND alone cannot keep a cycle reachable. A final table scan
reports unmarked endpoints with receivers in index order, skipping those
already listed for discard.

The shell checks indices and supplies one row or attachment at a time in
a private 80-byte record. G advances the cursors and requests each mark
or report. For a table prefix of N rows the limit is 147N + 3 calls.
Two scans take 2N turns. Each reached queue takes at most one end check
and 16 messages of eight grants and an end check each. Three more calls
change phases and finish.

The fixture holds 4,096 rows and 4,096 message records. Only a completed
walk publishes counts. A bad index, excessive count or exhausted budget
returns `UINT32_MAX` from the shell and invalidates the scratch lists.
The trial never discards a message. Live reachability and discard stay
in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-reach.md)

### From reachability to discard

The [discard executable](../bedrock/test/discard.c) also starts with the
same [walk](../bedrock/test/reach.h) as the seventh trial. Its C path
uses `reach_unreached` and follows `untakeable_discard` and
`untakeable_check` in [mailbox.c](../bedrock/mailbox.c) around the FIFO
drain. The fixture keeps object rows allocated throughout.

```mermaid
flowchart LR
  A["2 holds RECV on 4<br/>4 holds RECV on 2"] --> B["G reach reports 2, 4"]
  B --> C["G checks both, then lists 2, 4"]
  P["10 already waiting"] --> D["Discard stack 10, 2, 4"]
  C --> D
  D --> E["Drain 4, 2, 10"]
  E --> F["Check 2 and 4 have no receivers"]
```

The [G handoff](../bedrock/test/mailbox_handoff.g) checks that the whole
list fits above earlier work and each entry names an unreached Channel
with receivers, in strictly increasing order. It then asks the shell to
mark and append each endpoint and record the clipboard, UDP and port
close requests in that order. Marking both sides first prevents a final
RECV from listing either twice. The shell runs the G discard loop even
if the walk found nothing new. Only after all work drains does G check
that each candidate is marked, empty and without receivers.

The shell supplies one candidate in a private 64-byte record. Three
passes over at most 512 entries, each with an end turn, add at most
1,539 calls to the separate walk and drain bounds. A failed walk or
list check stops before any close. A later refusal stops the trial
without undoing earlier effects. One thread owns all tables. Device
callbacks, cell delivery, unbinding and final release remain outside
this comparison. Live Bedrock still uses C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-handoff.md)

### Bounded mailbox unbinding

The [eighth trial](../bedrock/test/unbind.c) starts after the queues
drain. Freeing a blob table’s Memory left a one-based list number on
the stack. Bedrock still holds each object on that list. The reference
follows the second loop of [`mailbox_discard`](../bedrock/mailbox.c)
with [`object_unbind`, `share_repay` and `object_release`](../bedrock/cap.c).

```mermaid
flowchart LR
  A["Pending tables 1, 2"] --> B["Detach table 2"]
  B --> C["Refund two objects"]
  C --> D["Release Space READ"]
  D --> E["Release pager SEND"]
  E --> F["Detach unpaid table 1"]
  F --> G["Release catalog READ"]
```

The shell passes [G](../bedrock/test/mailbox_unbind.g) a private
64-byte record and an object kind. G takes the last pending list first.
The shell copies its indices and clears the count and payer. If a share
paid for the list, G checks that repaying the full count leaves room for
its queues. The shell applies the refund once and checks the result
before releasing any hold. A list still on loan from Bedrock has no
share to repay.

G visits the copy in binding order, choosing READ for a Space or
unbound Memory and SEND for a pager. No hold grants RECV or names
another bound table. At most 96 lists with 60 holds each take 5,857
calls including one detach per list and the final stop. An invalid
header stops before that detach. A bad hold stops before its release
and leaves earlier effects in place.

The fixture compares all lists, shares and object rows, including
repeated holds and the order of refunds and releases. It records the
last sender signal before peer delivery. Space and catalog have other
holders. Store callbacks and final object and pair teardown are outside
this trial. Live unbinding stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-unbind.md)

### Final endpoint pair teardown

The [release executable](../bedrock/test/release.c) also compares the
last loop of [`mailbox_discard`](../bedrock/mailbox.c), after queue
drain and blob table unbinding. Its C reference pops the unheld
endpoints in reverse order and calls [`endpoint_unheld` and
`endpoint_pair_free`](../bedrock/cap.c). Both ends of a Channel can
be on the stack. Nothing allocates a new entry during this pass.

```mermaid
flowchart LR
  A["Pending endpoints 63, 64"] --> B["Pop 64"]
  B --> C["Both unheld and drained"]
  C --> D["Free 63 then 64"]
  D --> E["Pop 63 and skip its cleared row"]
  F["Only 4 listed"] --> G["Peer 5 still holds SEND"]
  G --> H["Keep both rows and their charges"]
```

The shell reads the current row and supplies the peer if needed.
[G](../bedrock/test/endpoint_teardown.g) takes a private 72-byte record
and returns one action per pop. It skips a row already cleared with
its peer. For an unheld endpoint it checks that the two distinct
Channel rows name each other and have the same owner. A held peer keeps
both entries. Otherwise neither may have senders, receivers, receiver
records, messages or waiters. The shell then calls the existing
[G release](#final-object-release) for the peer and endpoint, publishing
both refunds together.

At most 16,384 pops and a final stop take 16,385 teardown calls. Each
pair can add two release calls once. A bad pair or a short reservation
stops the trial before changing that pair. Earlier releases stand.
The comparison includes pop order, share and ancestor charges, queue
reservations, backing debt, table bytes and free bits. It ends before
`store_notify`. The live path stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-teardown.md)

### Discard, unbinding and pair teardown together

The [discard executable](../bedrock/test/discard.c) also runs all
three loops of [`mailbox_discard`](../bedrock/mailbox.c) over one
object table. No entry is reused between passes. One queued message
can give the two later loops work on opposite ends of the same pair.

```mermaid
flowchart LR
  A["Drain queue 2"] --> B["Drop RECV on 4 and drain queue 4"]
  A --> C["Free blob table and save its list"]
  B --> D["Unbind after all queues drain"]
  C --> D
  D --> E["Refund bindings and drop SEND on 5"]
  E --> F["Free 4 and 5 once"]
  F --> G["Record store notification"]
```

After each release the shell gives [G](../bedrock/test/mailbox_finish.g)
the pass, object kind, remaining holds, binding list number, two stack
counts and object table bound. On the last hold of a blob table the
shell saves its list number across [Memory release](#final-object-release).
On the last hold of a Channel it lists the endpoint. A queued RECV can
also list another queue for immediate discard. A bound SEND cannot.

At each pass boundary G chooses the next action. The shell calls the
shared [unbinding](../bedrock/test/unbind.h) and
[pair teardown](../bedrock/test/teardown.h) loops even when earlier
stacks were empty. G requests store notification only after all three
stacks empty. The existing loop bounds apply, with one extra decision
per released grant or binding and three more to advance and finish.
An invalid step stops before the next pass. Earlier effects stand.

The fixture compares the order of releases, service requests, refunds
and pair decisions, plus queues, binding lists, pooled Memory bytes,
free bits and shares. It records peer offers and store notification
without running callbacks. A single thread owns the tables. The trial
starts with a discard stack, outside the reachability walk. Live
Bedrock stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-mailbox.md)

### Reachability through pair teardown

The [discard trial](../bedrock/test/discard.c) now also follows the
three calls at the end of `cell_finish` in [mailbox.c](../bedrock/mailbox.c).
The reachability walk and [handoff](../bedrock/test/mailbox_handoff.g)
feed all three discard passes. An empty sweep still runs earlier work.
The shell records the request to notify the store before the final
check, just as C calls `store_notify` before `untakeable_check`.

```mermaid
flowchart LR
  A["Queues 2 and 4 hold RECV on each other"] --> B["Reachability lists 2 and 4"]
  B --> C["Drain 4, then 2"]
  C --> D["Unbind both tables and drop SEND"]
  D --> E["Free 2 and 3, keep 4 and 5 with an outside SEND"]
  E --> F["Record store notification"]
  F --> G["Verify 2 is free and 4 has no receivers"]
```

Only candidate indices survive across the passes. No allocation or
reuse can intervene. The shell reads each row again and supplies its
free bit in the same 64-byte handoff record. G checks that the row
is either a discarded Channel or a free entry with kind and discard
flag cleared. Neither may have receivers or queued messages. The
handoff still takes at most three passes over 512 candidates plus
three end turns. A failed walk stops before any close. A later failure
leaves earlier effects in place, including the notification request if
the final check fails.

The C reference uses `reach_unreached` and `endpoint_receiving` around
the three passes. The comparison includes discovery order, closes,
refunds, surviving queues and free entries. The shell records calls
out without running callbacks. One thread owns the fixture. Live
Bedrock stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-sweep.md)

### Capability drop through pair teardown

The [discard trial](../bedrock/test/discard.c) also starts at
`CAP_DROP`. It follows `op_cap_drop` in [cell.c](../bedrock/cell.c)
and `cell_cap_close`, `cap_release` and `mailbox_discard` in
[mailbox.c](../bedrock/mailbox.c). One thread owns a private table
step and its receiver records. No cell runs.

```mermaid
flowchart LR
  A["Drop slot 1 on endpoint 2"] --> B["Retire slot and detach receiver"]
  B --> C["Offer peer 3 and close queue 2"]
  C --> D["Drain 2, then 4"]
  D --> E["Unbind tables and release SEND on 3 and 5"]
  E --> F["Free both pairs and request store notification"]
```

The two [drop callers](../bedrock/test/drop.h) save the object index
before the slot becomes a free-list link. A bad submission or stale
handle returns `SYS_E_INVALID` without starting any pass. Otherwise
[the next G decision](../bedrock/test/mailbox_close.g) takes the kind,
close mask, remaining senders and receivers, discard flag and stack
count. The last SEND requests an offer to the peer. The last RECV
lists the queue and requests the three service closes unless it was
already listed. A SEND on the same endpoint can keep it alive after
its queue closes.

The [last-hold decision](../bedrock/test/mailbox_finish.g) then lists
an unheld endpoint or releases a blob table and saves its binding list.
All three passes run even when the drop adds no queue. No reachability
walk runs on a single drop. An invariant failure stops the trial with
earlier effects intact.

The trial includes a dormant reservation, a charged Space snapshot
with another holder and a last blob table hold. It records requests
to offer, close, report a Space capability gone and notify the store.
The dropped slot has no mappings, outstanding sends, borrower claim
or pending return notice. Device callbacks, final Space destruction,
live synchronization and the live C path are outside this comparison.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-close.md)

### Clone through pair teardown

The [discard trial](../bedrock/test/discard.c) runs one `CAP_CLONE`
and two `CAP_DROP` requests on the same table. It shares the
[clone callers](../bedrock/test/install.h) with the reservation trial.
The C reference calls production `op_cap_clone`. The other caller
uses the native G lookup, rights, reservation, admission and installation
decisions. Each path drops the source and then its own returned handle.
The [drop path](#capability-drop-through-pair-teardown) runs all three
passes on each successful drop, including when the worklists are empty.

```mermaid
flowchart LR
  A["Slot 1 holds SEND, RECV and DUPLICATE"] -->|"Clone RECV"| B["Slot 2 shares the receiver on 2"]
  B -->|"Drop slot 1"| C["Offer peer 3 and keep queue 2"]
  C -->|"Drop the returned handle"| D["Close and drain 2, then 4"]
  D --> E["Unbind both tables"]
  E --> F["Free both pairs and notify the store"]
```

In this two-queue example both slots share a receiver record. The first
drop ends SEND but leaves the FIFO in place. The second ends RECV.
Draining queue 2 releases RECV on 4. The two tables hold SEND on the
peers until unbinding. With a SEND-only clone the first drop drains the
queues and the second can free the first pair.

The harness checks the handle, receiver record, charges, ordered requests
and remaining state after each operation. It repeats the entire stream
under the timer. The SEND case crosses generation wrap. A Space case
drops a new snapshot before its source and checks both refunds alongside
earlier discard work. A stale source, denied rights or a full ancestor
stops at clone without consuming a slot or running a pass.

One table step suffices. The [reservation trial](#reserving-one-clone-slot)
checks growth separately. No new G calling convention or runtime support
is needed. The shell owns table and queue storage and records callback
requests. The stream driver below sequences the timed calls. Live
Bedrock stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Original timings](measurements/bedrock-clone-discard.md) ·
[Current timings and stack bounds](measurements/bedrock-cap-stream.md)

### Bounded clone and drop streams

The [discard trial](../bedrock/test/discard.c) accepts up to 64 private
requests on one table. Each holds a `sys_slot` and a source position.
Zero uses the literal handle in `a`. A positive position names an
earlier result, counting from one, and requires a zero `a`. This is
a replay format local to the test. No ring layout changes.

```mermaid
flowchart LR
  A["1 · Clone RECV"] -->|"Handle H"| B["2 · Drop H"]
  B --> C["3 · Clone into the freed slot"]
  C --> D["4 · Retry H"]
  A -. "Result 1" .-> D
  D -->|"Stale handle refused"| E["5 · Drop J"]
  C -. "Result 3 is J" .-> E
```

In this example the original slot stays live. Operations 2 and 4
both name result 1. Operation 3 reuses the free slot with a new
generation, so the second use of H returns `SYS_E_INVALID` and
leaves J intact. Operation 5 can still use result 3.

[G](../bedrock/test/cap_stream.g) advances a cursor and selects
clone, drop, refusal or completion. To resolve a reference it first
requests the earlier result without advancing. The shell checks the
index and supplies the full 64-bit value. Only a positive result
can stand for a handle. The usual lookup still checks the generation.
Both decisions use the same 32-byte record. The shell owns the
requests, results and tables. Each successful drop runs all three
[mailbox passes](#capability-drop-through-pair-teardown).

An overlong stream fails before dispatch. A refused request consumes
one position and records its error. An invariant failure in a pass
stops the trial with earlier effects intact. One table step can hold
the initial slot and 64 more. At most two stream calls per request
and one completion call give a bound of 129. No stream call stays on
the stack during a clone or drop.

The C reference walks the requests directly. Each prefix of two full
streams is replayed from identical initial state, comparing results,
slots, receivers, charges, queues, pool bytes and ordered requests.
The timers cover uninterrupted runs. The [test compiler](../src/tests/compiler.g)
checks the new record layout. No new runtime service is needed and
live Bedrock stays in C.

[Run the comparisons](running.md#bedrock-conformance-and-proofs) ·
[Timings and stack bounds](measurements/bedrock-cap-stream.md)

### C1. Lean from G

If pursuing a second emitter, start with the C0 subset and reject unsupported
constructs. A second emitter must follow every compiler change. Emit Lean
from checked G, returning the updated borrowed table on same-table moves
and distinguishing traps from refusals. Prove the generated definitions
satisfy the handwritten A6 rules, including for free lists and generations.
A broken proof must fail `gmake prove`. Compare both emitters on identical
streams. Agreement on those inputs leaves the translation trusted.

### C2. Init in G, and checked

G supports [independent start](lang.md#independent-starts) and
[stop by incarnation](../src/std/instance.g). The packaged desktop still
uses [C init](../apps/init.c). Follow [G4](source_plan.md#g4-the-root-function-in-the-language)
for the conversion. Expose halt when its authorized caller moves. Keep
desktop choices in the desktop. [Retire global reports](cells_plan.md#23-retire-global-exit-reporting)
independently. Verify the execution slot is reusable after teardown
even with the boot reader stalled and the owner's completion queue full.
Retain the result on the Cell through reuse.

Once C1 covers the starter, prove that reopening a label returns the same
Spaces, distinct labels select distinct Spaces and a [child name chain](system.md#two-ways-to-start-a-program)
stays distinct from an independent label with the same printed name.
