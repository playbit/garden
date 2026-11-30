# A small supervisor: a checked core, and what leaves `sv`

Status: agreed in outline on 2026-11-29, with what is still open under
"Decisions". The outline was written against main at `e77016f8`.
A0's count is built and the baseline below is from `ad29d046`. Like
the other plans it stays in the tree while its steps land and goes
with the last one (AGENTS.md 3, item 12).
[Project design](project.md) · [Shared ABI](../cell/sys.h) ·
[Mailbox Channels](mailbox.md) · [The store's model test](../lib/test/ostore_test.c)

## Goal

`sv` is what stands between cells. The goal is that the code a cell's
bytes can reach is as small as it can be, makes no host call of its own,
has a specification in Lean that its rules are proved on, and is run
against that specification and a fuzzer on the Mac.

Three tracks get there, and they differ in risk. Track A comes first
(Rasmus, 2026-11-29).

- **Track A** changes how `sv` is built, not what it does. The deciding
  code is separated from the Linux calls and compiled a second time for
  the Mac, as `lib/ostore.c` is. No change to `cell/sys.h`, to a cell's
  authority or to the cost of an op.
- **Track B** moves policy and formats out of `sv` into cells. Each move
  changes who holds an authority and adds messages to a path, so each
  needs a design note and numbers.
- **Track C** is the core in G, where Garden's guest code is to end up
  (docs/project.md section 7). The language cannot hold `sv` yet. Track
  A is arranged so that nothing in it is lost at the port.

The number to watch is **reachable lines**: the lines of the functions
that can run because of bytes a cell wrote. Those enter at three places,
a doorbell (`serve`), a fault (`cell_access`, `cell_fault_call`) and the
delivery of a message. Run `gmake sv-reachable` for the count by file.

## Where `sv` stands

At `ad29d046`, **13,154 of 24,533 lines** are reachable from the cell
roots. The host roots reach **5,223 of 24,533** lines. The columns
overlap. Each counts physical lines from the start of a reachable
function's definition through its closing brace, including comments
and blank lines. For assembly the span is the entry label through
`.size`. An inline function in a header counts once across all callers.

| Part | Files (a stem includes its `.c` and `.h`) | Total lines | Cell roots | Host roots |
|---|---|---:|---:|---:|
| Capabilities, objects, endpoints, queues | `cap` | 1,913 | 1,092 | 463 |
| The ring's ops, delivery, RAM and stacks, a cell's thread | `cell` | 5,008 | 3,494 | 819 |
| Spaces in memory | `space` | 3,381 | 2,260 | 130 |
| The store | `store`, `lib/ostore.c` | 5,064 | 2,965 | 1,459 |
| Starts, spawns, exits, the flush, the lock, PID 1's work | `main.c`, `sv.h`, `start.S` | 3,152 | 1,166 | 619 |
| The machine's memory | `room` | 460 | 201 | 176 |
| The task, confinement and grants | `task.c`, `task_mem.c`, `vm.h` | 590 | 374 | 58 |
| The boot space and the restart | `boot` | 772 | 233 | 111 |
| Devices | `port`, `udp`, `clipboard`, `time`, `display`, `input`, `input_abi.h`, `input_script.c`, `gpu`, `png` | 3,151 | 847 | 1,103 |
| The inspector | `inspect` | 286 | 208 | 0 |
| Linux calls, memory primitives, printing | `linux.h`, `mem`, `print` | 579 | 227 | 198 |
| Hashing | `sha256`, `lib/sha256.c` | 177 | 87 | 87 |
| **Sum** | | **24,533** | **13,154** | **5,223** |

The cell roots are `serve`, `cell_access` and `cell_fault_call`.
On a doorbell, `cell_run` calls `cell_drain` to check for an empty ring
before `serve`. A parked WAIT resumes directly at `serve` in `cell_turn`.
The host roots are the calls in `sv_main`'s loop over ready descriptors
and the flush thread's entry. The count follows possible source calls
from each group, including each clone site's own child entry.

What the plan rests on:

- **One lock serializes everything `sv` does for a cell** (docs/m3.md 1).
  Between two points where the lock is given up, `sv` is a sequential
  state machine, which is what a model test can drive.
- **`sv` has no host test and the tree has no fuzzer.** The libraries
  have model tests under ASan and UBSan that gate the build
  (`$(B)/ostoretest.ok` gates `sv`'s link). docs/project.md decision 9
  and section 8 name fuzzing of what `sv` parses, and nothing does it.
- **`cap.c` is nearly pure already.** It makes 13 distinct calls out of
  itself: prints, three questions to `room.c`, two allocations and a
  discard in `task_mem.c`, three direct Linux calls for the pool, and
  four into `main.c` and `cell.c`.
- **`sv` runs on two kernels now**, Linux under vzrun and unkernel in a
  browser tab (docs/web.md). A written seam toward the host serves both.
- **`sv` boots a root out of the store before any cell exists**
  (`boot_root_choose`). This is what makes the store hard to move.
- **A cell has no timer** but the one on the UDP Channel
  (`struct sys_udp_timer`). Several moves in track B would need one.

## The shape

```mermaid
flowchart TB
  subgraph guest["in the guest"]
    cells["cells"] -- "the ring, faults" --> core["the core: capabilities, delivery, the ring's ops, grants"]
    core -- "sv/host.h" --> shell["the shell: Linux calls, threads, the lock, epoll"]
    shell --> linux["Linux or unkernel"]
  end
  subgraph mac["on the Mac"]
    drivers["the invariant test, the fuzzer, the conformance run"] --> core2["the core, the same sources"]
    core2 -- "sv/host.h" --> model["a model host: it records grants, wakes and memory"]
    drivers --> spec["the specification in Lean, and its theorems"]
  end
```

The core keeps its files and its direct calls. `sv/host.h` declares what
it asks of the host. The shell defines those functions for Linux and the
model defines them for the Mac, chosen at link, so there is no function
pointer and no cost on the ring's path. A Makefile list names the core's
files, and a check on their objects fails the build when one refers to a
symbol that `sv/host.h` does not declare.

## Track A: the core under test

A step that moves code on the doorbell's path measures `tests/hello`
before and after, turn and turn about (AGENTS.md 2.5). The batched op
is 26 ns, and code placement alone has moved it by a nanosecond before.

**A0. The seam and the count.** Two changes that touch no file in
common.

- The count: a tool that prints reachable lines, for a cell's entries
  and apart from them for the host's, by file. It reads the call graph
  of the source, since the functions `-O2` inlines are not in
  `_build/sv`'s. A target runs it, outside the default build. Done when
  its numbers replace the estimate above.
- The seam: `sv/host.h`, written from what `cap.c` calls outside
  itself, the Makefile's list of core files with `cap.c` as its first,
  and the symbol check. `cap.c`'s three direct Linux calls become the
  host's, so that it includes no `sv/linux.h`.

**A1. Capabilities and objects.** `cap.c` compiled for the Mac and
driven by random ops from a seed. The test keeps no second
implementation in C: after every op it walks the core's own tables and
checks what must hold of them, as `endpoint_check` and
`cells_count_check` do in `sv` today.

- a handle resolves only in its own table and at its generation;
- a clone's or a move's rights are a subset of its source's;
- an object's `holds` is the capabilities that name it, in tables, in
  transit and `sv`'s own, and its `senders`, `receivers` and `writers`
  count the same way;
- an endpoint's list of receivers is what `endpoint_check` asks;
- a share's charge is the sum of what its slot's cells made and is never
  past its limit.

An op stream is a byte string, and the test prints a hash of the core's
answers to each seed's, so that a fuzzer can supply the bytes later and
C0's table in G can be held to the same answers. Done when the test runs
as A5 says, and when each check has been seen to fail on a build with
its guarded line removed.

**A2. The ring as bytes.** `serve_slots`, `dispatch`, `read_handles` and
each op's argument checks run against a buffer that stands for a cell's
RAM. This is the fuzz target that decision 9 promises. In the model
`sv_die` is a failure: `cell.c` calls it 99 times, and no bytes of a
cell's may reach one. ASan finds a read outside the buffer. A hook
rewrites shared memory between two reads of it, since another cell can
write a Memory object while `sv` reads a payload there.

**A3. Channels and delivery.** The mailbox code moves out of `cell.c`
into a file of its own as it joins the core (`holder_enter` to
`op_msg_recv`, about 1,300 lines). After every op: a message sent is
taken once or discarded under the close rule; a taker gets its messages
in send order; a credit is never spent twice; a pending sender hears
`TAKEN` or `CLOSED` once; capabilities in transit are conserved; a
completion queue never holds more than `SYS_CQ_ENTRIES`.

**A4. Grants.** The model host records every `task_map` and
`task_unmap`. After every op, each grant in each task is its RAM, its
ring and boot state, a stack alias, a Memory object it holds a
capability to with no more than that capability's rights, a display
buffer it holds, or a window of a space it holds; and none of them
outlives its capability or its cell. This is the statement of isolation,
and the step that brings `space.c`'s mechanism into the core, with
`lib/ostore.c` on a buffer as the store behind `sv/store.h`.

The places where an op gives the lock up in its middle (`vm_busy`, the
mappings ended ahead of their op, `sv_flush_wait`, the hand-off) become
two calls of the core, a begin and an end, so that the test can run
other cells' ops between them.

**A5. What runs when.** One harness turns a byte string into ops on the
core over the model host. Verification and fuzzing run on occasion and
their tools are optional (Rasmus, 2026-11-29): a Mac without Lean builds
and boots Garden, and a target that lacks its tool says so.

| Run | When | Needs |
|---|---|---|
| The invariant test: fixed seeds, the checks of A1 to A4 after every op, under ASan and UBSan | in `gmake`, when a core file changed: it is a regression test, and `sv` is not linked unless it passes | nothing new |
| `gmake fuzz`: the harness under libFuzzer | on occasion | Homebrew LLVM, which the build has (`libclang_rt.fuzzer_osx.a`) |
| `gmake conform`: the same op streams through the Lean model and the core, their results compared | on occasion | Lean |
| `gmake prove`: the theorems about the Lean model | on occasion, and when the model changes | Lean |

**A6. The specification in Lean.** Written by hand if C0 finds that the
compiler cannot make it (C1). A model of the core's state and one
transition for each op, with machine integers where the code has them.
It then grows a part for each of A1 to A4. It is kept in the tree,
under `sv/spec/`, with its toolchain pinned beside it.

- **Theorems** are about the rules, for any number of cells and slots:
  rights never grow along a clone or a move, the counts are conserved,
  the statement of isolation in A4 holds at the start and after every
  transition, a message is taken once.
- **Conformance** is what ties the theorems to the code. A theorem is
  about the model. The model is a program, so `gmake conform` runs it
  beside the core on the fuzzer's op streams and compares what each
  answers. A review of the model against the code, by a reader who did
  not write it, comes with every change to the model.
- **Drift** is the risk of a model written by hand: the core changes
  and the model does not, and the theorems go on passing about rules
  `sv` no longer follows. Two guards until the model is generated (C1).
  The conformance run finds a difference its streams reach. And the
  model records the hash of the core's sources and of the op table it
  was written against, so that `gmake prove` and `gmake conform` say
  "stale" when either changed since. The second says that something
  changed and not what.

Lean, and not a bounded checker of the C, because the core's C is to be
replaced by G and a proof about the rules outlives the language they are
written in. The class of error a C checker finds is what ASan and UBSan
find under the fuzzer until then.

**A7. The documents.** docs/project.md decision 9 becomes true as
written, section 6 gets this work as an item, and docs/running.md gets
the recipes.

The order is A0, A1, then C0, then A2, A3 and A4. A1 is the smallest.
A2 has the most value for its size, since it is where a cell's bytes
are parsed. C0 comes early because its answer decides how the Lean is
made: by hand as A6 says, or by the compiler (C1). No part of A6 is
written before it.

| Assignment (one owner per row) | Owns | State |
|---|---|---|
| The count (A0) | the tool under `tools/`, its target, the numbers in this file | done, rsms/garden#335 |
| The seam and the capability test (A0, A1) | `sv/host.h`, the core list and the symbol check, `sv/test/`, what changes in `cap.c` | merged in [#337](https://github.com/rsms/garden/pull/337) and [#338](https://github.com/rsms/garden/pull/338) |
| B1's note | B1's section of this file | done, rsms/garden#339 |
| B1, built | `struct sys_cell_start`, the open by label, `op_cell_start` and `sv_cell_start`, init's `cell_start`, B1's tests | starter-supplied grants and writer exclusion by object built; 13,295 cell-reachable lines |
| The capability table in G (C0) | a namespace under `src/tests/`, the hand translation, the trial's write-up | A1 merged. C0 is next in the planned order. |
| The ring as bytes (A2) | the ring's ops in `cell.c`, their part of `sv/test/` | A1 merged. A2 shares `cell.c` with B1. |

## Track B: what leaves `sv`

Something leaves when a cell's bytes reach it, when it is policy or a
format and not the mechanism of isolation, and when the move's cost has
been measured. What no cell's bytes reach (the mounts, the command line,
the cells' limit) only has to stay out of the core's list of files, and
needs no executable of its own in front of `sv`.

A message between two cells costs about 50 µs for a request and its
reply (docs/measurements/el0-cells.md). That is the unit every move
below is priced in.

**B1. Which data a cell gets, decided by its starter.** Before B1, `sv`
opened or created the heap and default store from the start label. Init
now supplies a Space handle for each. A start with a different label and the
same grants gets the same data. A start with the
same label and different grants gets the other data. The first caller is
in `apps/init.c`. The 328-byte start struct and its size in ring
word `c` were approved for implementation on 2026-11-29. Init's
`cell_start` is already the common call for the boot line, starts by
hash and desktop restarts. C2 can port that one policy and run the
same acceptance tests. Waiting for
C2 would also put G's System capability and start/stop surface on B1's
critical path.

```mermaid
sequenceDiagram
    participant I as init
    participant S as sv
    participant C as new cell
    I->>I: Choose data labels and derive spawn key
    I->>S: SPACE_OPEN with System, heap label, HEAP
    S->>S: Derive ID with the heap salt
    S-->>I: Heap handle
    I->>S: SPACE_OPEN with System, store label, DEFAULT_STORE
    S->>S: Derive ID with the store salt
    S-->>I: Store handle
    I->>S: CELL_START with both Space handles, struct size and optional resource Memory
    S->>C: Move the Spaces and give the child READ on its resources
    S-->>I: Slot and incarnation
```

**The start.** Keep the first eight `uint64_t` words of
`struct sys_cell_start` in order (`binary, size, boot, sync, flags,
slot, incarnation, ram_share`). Follow them with `uint64_t heap, store,
spawn_root[2]`, then `char name[SYS_BOOT_PATH_MAX]`. That is 328 bytes.
Pass its size in ring word `c`. Word `d` carries the optional frozen
executable-resource Memory handle. Use zero for a binary without
resources. Words `e` and `f` are zero. [Executable resources](https://github.com/rsms/garden/pull/346)

Check `c` before reading the struct. A pre-B1 caller puts zero or a
valid resource handle in `c`. Neither equals 328 because a valid handle
has a nonzero generation above its low 16 bits. In the other direction,
the #346 supervisor rejects a nonzero `d`. With `d = 0`, 328 in `c`
cannot resolve to a Memory handle. Both mixed pairs refuse the start.

Keep the bounded, NUL-terminated name for the console, inspector and
EXITED, where init also distinguishes named spawns for the replicator's
rescan. The separate 16-byte key seeds descendants' table names. Neither the
printed name nor the key opens either input space.

`op_cell_start` checks System WRITE, copies the struct once, and checks
the binary, flags, slot, share and optional, distinct boot/sync endpoints
as today. Resolve both required handles in the starter's table. Require
distinct live Space objects with READ, WRITE and DELEGATE (TRANSFER and
DUPLICATE), the rights a direct start gives its app today.
Return INVALID for a missing, stale, wrong-kind or aliased grant and
RIGHTS for insufficient rights, including a snapshot-only binding.
Check room for the slot, fresh table and heap block zero against the
supplied heap. Verify the binary declaration against the private copy.
Once preparation succeeds, move heap, store and any endpoints together
with their rights. Revoke the starter's mappings through the moved
handles and put the **child's** handle numbers into `sys_boot_info`.
Publish the incarnation and run the child.
On error the starter keeps every handle and the output is untouched.

For a nonzero `d`, check the starter's Memory handle for READ and
DUPLICATE and require that it is the only capability to the object, with
no writers. Admission checks the target slot's budget and transfers the
allocation charge to that slot on success. Keep #346's
resource-presence and payload-size checks against the private binary
copy. On success the child gets a READ handle in `sys_boot_info.assets`
and the starter keeps its resource handle. Init drops its temporary
resource handle on success and on every refusal, including a failed
Space open. Same-binary spawns inherit the retained resource object
and separate programs use their enrolled resources as in #346.

**Acquiring the pair.** Allow the booted init to open the heap or
default store of any label. To restart an
existing cell, init uses its original label for both opens (the binary
path on an ordinary test line). It can also choose two different data
labels or pass handles it already holds. The name printed by
`CELL_START` is independent. Keep init's gateway checks for system
labels and reserved names.

Use `SPACE_OPEN` with `a` = System handle, `b` = label IPA, `c` = byte
length excluding NUL and `d` = 1 (heap) or 2 (default store). Flags,
`e` and `f` are zero. Require the caller to be `sv_init_cell` and its
System handle to have WRITE. A delegated System handle still allows its
holder to start with spaces it holds. For the new open, reject any other
selector and any length outside 1 through `SYS_BOOT_PATH_MAX - 1` with
INVALID. Check the IPA range (BOUNDS), copy the label once into `sv`,
reject an embedded NUL with INVALID, then append the terminator.

`sv` calls `boot_space_id` with the checked kind. Hash the fixed
`garden heap` or `garden store` salt **including its NUL**, then the
exact label bytes **excluding their NUL**, with SHA-256. Use the first
16 digest bytes in stored order. Init derives the descendant key by the
same rule with `garden table root` and the original start label. This
recovers the existing ids without a name table, disk migration or cache
of writable handles. [Store compatibility](store.md)

**Why the lookup takes a label.** On existing disks the heap, default
store and RAM snapshot all have `STORE_NO_OWNER`. Their records have
no field for which of the three they are. A raw id plus a caller's
claim of “heap” would grant a known snapshot. The caller supplies only
the kind and the label. A snapshot of the same label
uses `garden snapshot\0`, the label and a little-endian 32-bit slot.
Neither allowed selector constructs that input. Spelling the snapshot
id in hex hashes those characters as a label. This relies on the
existing 128-bit ids resisting a second preimage. If two derivations
collide, the old record alone cannot distinguish them.
[Object records and ownership](store.md#object-0-the-records)

With `d = 0`, preserve today's id-based ABI. A Space handle opens a
child only under its recorded owner. `SPACE_CREATE` requires a writable
Space owner and returns a generated id. Neither reaches an existing
ownerless root. A System handle with `d = 0` is INVALID, even for init.
The zero-handle open by id remains exclusive to the registered
replicator, which refuses private spaces and gets READ alone on the
boot space. This limits init's direct lookup. Init retains its existing
authority to designate the replicator.
[Store plan §13](store_plan.md#13-step-3-an-owner-a-birth-and-a-deletion)

Under the lock, look up the derived id or prepare a one-block, zeroed
root at that id. Grant READ, WRITE and DELEGATE. Return INVALID for
zero, the boot-space id, owned or private records and held anonymous forks,
BUSY for an id pending another start, and FULL on exhaustion. Check
the store's index before creation at a derived id, including a spawn's,
so a record hidden from ordinary opens still occupies its id.

Preflight the handle slot, global Space object and store room. Charge a
new top-level Space object to `sv` as at boot today, so moving its grant
out does not accumulate charges against init. For a missing root, use
an ownerless NEW record on the existing recovery list, with the pending
birth marked on the live Space object. Reserve room for both births
before accepting the start and publish them under the same lock after
the last fallible step. Only pending start roots are born this way.
Last close or recovery retires an unused one, as for an anonymous fork.
Init drops every acquired handle when preparation or start fails. Thus
a stream of refused labels cannot fill the disk with born empty roots.
Existing records keep their ids, owners, flags, children and contents.
The disk at a flush contains either recoverable NEW records or the
ordinary born roots that earlier supervisors already read.

**An abandoned root still in the index.** Last close can defer an unlink
when the store has no metadata room. After a power cut the bounded walk
at open can likewise leave a NEW record indexed until a later flush.
The pending-birth mark was on the live object. The disk cannot distinguish
an abandoned start root from an abandoned anonymous fork. Both are subject
to the same last-close and recovery rule. [Record lifetimes](store.md#object-0-the-records)

For a heap or default-store id derived from the checked label, including
a bootstrap label, finish that unlink before creating its replacement.
This applies only to an indexed, ownerless, non-private NEW record with
no live Space object. Check the reserved ids first. A grant in a table
or queued message holds the object. A held pending root still returns
BUSY and a held hidden fork still returns INVALID. Keep the ordinary
id-based and spawn lookups as specified.

Use the store's normal unlink and recovery walk for the abandoned record
and its children. Never give its bytes, children or record identity to
the new cell. Once the id leaves the index, acquire a fresh one-block
zeroed root under the usual room and birth rules. If room for the unlink
or creation depends on pending metadata, finish a flush and recheck the
lookup under the lock. Bootstrap can do this before the flush thread
runs. If the store still lacks room, report exhaustion. Keep background
reclamation bounded. Neither a new disk field nor a scan for labels is
needed.

**Two different BUSY checks.** For `SYS_BINARY_ONE_WRITER`, including
main's default WRITE bit in the extended declaration, consult the
*supplied store object* under the lock. From `object.writers` subtract
the one WRITE being moved and the replicator's other WRITE handles to
that object. Any remainder means BUSY, even another handle in init's
table or a WRITE in a queued message. The move preserves the count.
A READ clone or a replicator watch alone permits the start. The rule
comes from the incoming binary's declaration. An unflagged start can
share a writable store. Unnamed workers of a flagged binary get its default
store with READ alone. [Default store and writer rule](kv.md#5-the-runtime-and-the-embedders)

Separately, a writable *window* of the replicator on either space means
BUSY. Check at root acquisition and at start by space index. In the
reverse direction `held_by_other` prevents a writable replicator map
while any other cell holds a cap, including in transit. Holding the
acquired pair through the move closes the interval between lookup and
installation. A failure on the second open must release the first
before init backs off. Report which check refused the start even when
the refusal came on an open. [Replicator exclusion](kvr.md#2-the-reader-in-another-cell)

**Boot and development starts.** Before any cell runs, `boot_root_choose`
selects the saved slot and its supervisor. `boot_root_cells` loads the
slot's init and gives it the existing heap and binary cache under
`/garden/_build/apps/init.bin`, the root capabilities, and the boot
Space and selected slot in WORDS. A `first=` boot uses init's actual
path. These two starts are made by `sv`. Init's `root_binaries` looks up
each role's *binary* by the hash in the saved line. Its existing role
label, e.g. `source`, selects the data pair exactly as on the last boot.
Staging a replacement role binary must reopen the same data. A saved
good root can still boot its own supervisor/init pair and read the disk.

Keep `fork=<slot>`, `snapshot=<slot>` and `discard=<slot>` on the bare
test line, where `boot_bare` is the starter and `first=` excludes all
three. A fork gives the selected cell two fresh anonymous copy-on-write
spaces, so a writer on the original store permits the forked start.
Its commits leave the originals intact, last close or recovery
retires the forks, and its spawned children's durable spaces follow the
originals. A RAM snapshot is checked at boot and written at exit using
the old `garden snapshot\0`, path and little-endian 32-bit slot. It
does not restore RAM. Discard is the runtime's permission to replace
incompatible persistent roots. On a load init passes `SYS_CELL_DISCARD`
in the start flags, and spawns inherit it. Discard selects the same
spaces. [Stored forks](store.md#object-0-the-records) · [RAM snapshots](m2.md)

**Keep both spawns local.** `SPAWN` and `SPAWN_PROG` keep their ring
ABI. Retain the admitted program heap/default-store identities and
rights for same-binary descendants. Those identities come from the
grants. An unnamed worker of a *named* worker still gets the binary's
default store. If a supplied space has since been retired, refuse a
spawn that needs it. Never recreate a supplied input from an id or
retain a spare WRITE handle. A bare fork records the original pair for
this purpose.

A named child's table uses the existing `garden spawned table\0` hash
of the word followed by its parent's 16-byte key. For a direct parent
use `spawn_root`, for a named parent its table id. Create the table
under the spawner's store. On a hit require that owner, with the one
case below for disks written before owners existed. Keep the live-table
BUSY check and the ban on a word from an unnamed parent. For a separate
program, retain enrollment, boot-type and endpoint checks. Its internal
label is `#` followed by the hex SHA-256 of the child's table key and
the code hash, using `#` for an absent word when deriving the key. Keep
the old heap and default-store derivations from it. Its table owns the
heap when named, otherwise the spawner's store does. Its own default
store, when used, belongs to that heap. Check these owners on hits too. A requested
namespace binding is still a separate snapshot-only capability.
[Spawn and program authority](mailbox.md#6-spawn-and-the-cell-object)

**Named tables on early version 3 disks.** Named spawns in `55bcfd87`
already kept data under these table ids. Their records have owner zero.
Store step 3b added owners on creation and continued opening these
records in place. A disk that has since reached version 4 or 5 can
still hold one. [Version 3 compatibility](store.md)

For an ownerless hit at a named table id, require the original chain.
When `sv` opens the default store by label, it knows both the store
object and the `garden table root` key for that label. Keep that key
with the live store object. Bootstrap establishes the same pair for
the original store, including on a bare fork. A direct start qualifies
for the old chain when its supplied store has that key and its
`spawn_root` equals it. A move of the grant preserves the association.
An id-based open supplies no evidence of the label.
A named child of a qualifying parent continues the chain at the table
id derived from its word. Keep this fact with the admitted identities
for descendants. An unrelated store with a chosen key cannot establish
the chain, even by first creating a table.

On that chain a born, ownerless, non-private table at the derived id
can be reopened in place. Keep its id, contents and zero owner. Apply
the usual live-table and replicator exclusions. An ownerless named-table
hit outside this rule returns `SYS_E_INVALID`. Program heaps and program
default stores were introduced after 3b and always require their
recorded owner.

A starter may supply a store made by `SPACE_CREATE` before a commit
has given it birth. `CELL_START` moves the grant and leaves that record
NEW. A named spawn needs the store to own a durable table. An unnamed
`SPAWN_PROG` needs it to own the program heap. If a spawn would create
one of those spaces under a supplied store that is still NEW, return
`SYS_E_INVALID` before creating a record or consuming a handle. The
cell can commit the store under the usual owner rule and retry. An
unnamed same-binary worker can use the admitted pair throughout.
[Store births and owners](store.md#object-0-the-records)

**What leaves `sv`.** Init's `cell_start` selects the heap and default
store for boot-line, cached and recovery starts and derives the descendant
key. The `sv_cell_start` path takes both objects directly. It no longer
calls `derived_id`, `boot_space_id`, `boot_space_find`, `space_heap` or
`space_default_store`. Bootstrap still uses these functions. The label
open and program derivations use the salts in `sv`, and `snapshot_id`
still uses `derived_id`. `start_memory` prices block zero of the selected
heap by identity.

The grants change deleted `boot_store_find`, `boot_space`, `boot_space_at`,
`start_room`, `space_boot_room`, `space_boot_objects`, `space_objectless`,
`space_boot_busy`, `space_boot_fresh` and the private `BOOT_HEAP` and
`BOOT_STORE` constants. Spawn still uses `spawn_name`, `spawn_check`,
`table_live`, `program_heap_name`, `sv_cell_spawn`, `spawn_spaces`,
`space_table_id`, `space_table_objects` and `space_spawn`. Store ownership,
the legacy table check, replicator exclusion, object counts, capability
moves and boot-info installation remain in `sv`.

The first step deleted `started_under`, `space_store_held`,
`space_store_holder` and `one_writer_refuses`. Both starters now check the
selected object. `cell_writes` identifies a holder for the refusal, skipping
the incoming WRITE and the replicator's. A queued WRITE produces the
generic diagnostic.

| `gmake sv-reachable` | Cell | Host | Total |
|---|---:|---:|---:|
| Before B1, `c5786796` | 13,160 | 5,226 | 24,563 |
| Writer check merged, grants baseline `f523c395` | 13,142 | 5,226 | 24,518 |
| Before the review fixes, `75711cb0` | 13,214 | 5,228 | 24,675 |
| Starter-supplied grants before executable resources, `56b5c457` | 13,226 | 5,233 | 24,689 |
| Main with executable resources, `a96a04c7` | 13,211 | 5,227 | 24,623 |
| Starter-supplied grants with executable resources | 13,295 | 5,234 | 24,792 |

Against main with executable resources, the grants change adds 84 cell-reachable
lines, seven host-reachable lines and 169 total lines.
[Writer check timings](measurements/sv-b1-store-writer.md) ·
[Grant timings](measurements/sv-b1-start-grants.md)

**Cost.** Count ring ops to select the spaces and start the cell. Binary
cache work, device wiring and the child's own ops occur on both sides.

| Successful path | Before B1 | B1 | Added cell-to-cell messages |
|---|---:|---:|---:|
| Init starts a boot role, a loaded app or a replacement | 1 start | 2 opens by label and kind + 1 start, including first use | 0 |
| Starter already holds the pair | 1 start | 1 start | 0 |
| Same-binary or separate-program spawn | 1 spawn | 1 spawn | 0 |

Init may batch the two independent opens in one doorbell. The start
depends on both results. A refused start that acquired both requires
two drops if init abandons the attempt. A gateway START already has
one request and one reply to init. Routing an ordinary spawn through
init would add two messages, about 50 µs per spawn at the measured
request/reply cost. That number prices IPC only. Measure warm and
first-use starts and rerun hello before and after the implementation.
[EL0 measurements](measurements/el0-cells.md)

**Acceptance.** Exercise the direct-start cases through init, as well as
the bare recipes. Use a disk populated on the old build for the reboot.

| Coverage today | What to check for B1 |
|---|---|
| `tests/resource-launch.py` and mixed init/supervisor boots | Start binaries with and without resources. Check the initializer and both spawn paths. With a bad resource handle, refuse the start before moving any grants or publishing the incarnation. Check both mixed-version directions against the #346 ABI, including a resource-free start. |
| `tests/spawn`, `tests/header`, `tests/share`, `tests/refuse`, `tests/cells` | Keep first-message moves, lifecycle, shared heap, slot/share limits and retry after host refusal. Exercise the parent through `first=` as well. |
| `tests/owner` | Its three boots retain child ids, bytes, retirement and wrong-owner refusal. Keep the two-binary stranger test. Add a test init that separates the label from the grants, checks aliased and under-righted handles and retries with all four handles intact. Its delegate with System WRITE must be refused a root lookup. |
| `tests/owner`, `tests/proggrant` through the test init | Start with an uncommitted cell-created store. Check that it stays NEW and an unnamed same-binary worker can use it. Try a named spawn and an unnamed program spawn with fresh ids. Both return INVALID, both ids remain absent, and the caller retains its attachments. Commit the store, retry both with the same handles, and reopen the table and program heap through that store after reboot. |
| `tests/owner` on a pre-B1 disk made with `snapshot=0` | Save all three ids for one path. Check the old ids and bytes through both label opens. Give init the known RAM-snapshot id. Raw opens with System and with zero must return INVALID. Reboot bare and verify the original snapshot before the next write. |
| Init's new `SPACE_OPEN` arguments | Refuse an unknown kind, an empty, overlong or NUL-containing label, and an out-of-RAM range. The snapshot id spelled in hex is a valid label. Check that it yields the heap id derived from those characters, then drop the grant. |
| `tests/proggrant`, `tests.progspawn` | Retain the SEND-only endpoint, the child's heap opened through its table, and refusals for missing bindings, unknown code and wrong boot type. Exercise a mismatched owner at a pre-existing child id. |
| `tests/spawnbinding`, `tests.snaproots` | Bind the parent's actual store when its printed label names other data. Keep the parent's WRITE and the child's pinned, snapshot-only read, including the refusal of live map, grow, commit and clone. |
| `tests.spawncount`, `tests.counter` | Reopen the nested named tables and counter under old ids. Keep live-name BUSY and reuse after exit. Try two printed labels for one store, and identical printed paths for different table chains. Check a queued WRITE, a READ clone, a flagged and an unflagged start. |
| Named tables created before store step 3b | Populate a version 3 disk with the pre-owner supervisor. Reboot through init and bare on separate copies. Reopen the original named and nested tables and check their ids, bytes and zero owners. Change only the printed label and repeat. With an unrelated store and the old key, refuse the ownerless hit and keep the caller's attachments. |
| `tests/counter`, `tests/kvsync`, `tests/hello`, G schema-change recipe | Fork and then reboot the original, compare two RAM-snapshot boots, and exercise discard with a changed root type on both the bare and loaded paths. |
| `tests/desktop/recovery.py` and its `contention.c`, `tests/journal` | Keep the replicator's writable heap across restart, see BUSY then recovery. Repeat for the store and with a watch alone. Releasing a partly acquired pair must let the replicator proceed. |
| `tests/fs-local.py:staged_roots`, `tests/store-services.py` | Stage and boot from the cache, replace a role by hash, and check the role's data, pins and fallback on the old disk. Interrupt a first acquisition and exhaust room before a start. Reopen and check that no rejected label took a durable record. |
| Interrupted acquisition behind a recovery backlog | Leave an ownerless NEW root indexed when the production startup walk stops. On separate copies, reopen its label through init and boot it bare. Verify the replacement starts zeroed at the derived id and the abandoned data stays unreachable. A held pending root still refuses a second acquisition. |

**B2. The clipboard to its cell.** `clipboard.c` keeps device framing
and each session's rights, 389 lines of which a cell reaches 207.
`sys.clipboard` exists. `sv` would keep a port and the cell the rest.

**B3. Test facilities.** The frame dump (`png.c` and the hashes in
`display.c`) can be a cell that reads frames through `INSPECT`, which
`inspect_display` already serves. The input script needs a timer in a
cell. The UDP Channel's deadline is one caller of such a thing and the
script would be the second, so a general one-shot deadline on a Channel
is justified only when both use it.

**B4. The store: a gate, not a step.** The store and the spaces are
5,225 of the cell-reachable lines at `ad29d046`, so `sv` cannot become
small while it holds them. Track A puts under test the files that hold
7,421 of the reachable lines: `cap`, `cell`, `space`, `room` and the
task's. It does not make `sv` small. B1 moves a choice and books no
lines until it is built and counted, B2's file has 207 reachable lines
and B3's two have 111, so with B1 to B3 done about 12,800 lines are
still reachable. The store is not moved in this plan:

- `sv` reads the boot space out of the store to find init, before any
  cell runs.
- A first store to a closed window costs 83 µs today
  (docs/measurements/el0-cells.md), and a store behind a cell adds a
  message round trip to a block's load and to a commit.
- `lib/ostore.c` has the strongest test in the tree, crashes included.

What the plan does instead is keep `sv/store.h` as the seam, 186 lines
today, and put the mechanism on `sv`'s side of it under A4's model. A
trial then answers three questions before anyone decides: whether a
read-only core is enough for `sv` to boot a root, what a commit and a
first access cost through a cell, and what `sv` must still check of what
the store cell says.

**B5. The small devices stay.** The ports, UDP, time, input, the
display's tick and the GPU ring's set-up are about 2,000 lines of which
a cell's bytes reach about 530, and each needs a host call a confined
cell cannot make. The count by device is available from `gmake sv-reachable`.

## Track C: the core in G

G is where `sv` is to end up (docs/project.md section 7), and
docs/lang_plan.md section 5 leaves the rewrite as a decision of its own.
This track says what the language lacks for it and how track A prepares
it. It schedules one trial and no port.

What G already gives the core: no recursion and no function pointers,
which Tier A asks for; checked arithmetic and no unchecked mode; and
`load` and `decode`, which copy a value out of bytes and then judge the
copy, the way a cell's bytes have to be read.

What is missing:

- **A target that is not a cell.** G compiles against the cell runtime.
  Its data stacks are backed by `sv` through faults, and in `sv` there
  is only the host below.
- **Raw code.** `raw fn`, `asm` and `at` are parsed and refused with
  `E031` (docs/lang_plan.md A9). The shell needs them, and the host's
  calls with them.
- **A call from C into G.** There is none, by a decision
  (docs/m7.md 10, decision 4). A C shell cannot call a G core, so the
  core in G would be the program and the shell its runtime, with
  `sv/host.h` as the builtins of that target.
- **Threads.** A G program is one single-threaded cell. `sv` runs a
  thread for each cell under one lock.
- **A failed check traps.** In `sv` a trap ends the instance, so "no
  bytes of a cell reach a trap" has to be shown, not assumed.

How track A serves the port: the core is the part with no host call and
no thread of its own, so it is the part G can hold first. The Lean model
and the op streams do not know which language the core is in. A G core
is accepted when it answers the streams as the C core and the model do.

**C0. A trial: the capability table in G.** After A1. The table's ops as
a G namespace, run in a cell, replaying the seeded streams of A1's test
and printing a hash of its answers to compare with the C core's. It
measures a clone and its drop against today's 83 ns
(docs/measurements/cap-table-growth.md). It also tries a bounded
checker, CBMC, on the C the compiler emits for it: emitted C has no
undefined behaviour by construction, so what such a checker can show is
that no trap and no `assert` is reachable within its bounds, which is
the property the last item above asks for. The data stacks' fixed
addresses and the runtime's calls need stand-ins for it, and the trial
says whether that is practical. Last, the table's G is translated to
Lean by hand, definition for definition, to see what C1's output would
look like and whether A6's theorems can be proved of it. What the trial
finds missing goes to docs/lang_proposals.md.

**C1. Lean from G.** A second emitter in `lang/`, beside the one for C:
the checked program as Lean definitions, a trap as an error value. With
it the model of what the code does is not written by hand and cannot
fall behind: a change to the core changes the Lean, and a theorem the
change breaks stops `gmake prove`. G suits this. It has no recursion, no
function pointers and no general heap, every borrow has a root, and
arithmetic is checked, which is what lets a program be read as plain
functions.

- What stays written by hand is what to prove. A6's model becomes the
  short statement of the rules, and the theorems say the generated
  definitions behave as it does.
- Those proofs are harder than A6's, being about tables with free lists
  and generations and not about sets.
- The emitter is trusted to mean what the C emitter means. The
  conformance run checks that: the Lean and the C of one G program,
  on the same streams.
- It needs the core in G, so it follows C0 and a decision to port.
- It is not built first, or for the whole language. The C emitter is
  about 14,000 of the compiler's 45,000 lines, by its files' names, and
  a second back end has to follow every change to the language from the
  day it exists. G also has what does not read as plain functions
  without design: references that retarget and join, views, links,
  coroutines, and `while` and `loop` with no bound. C0 says which of
  these the core uses, and the emitter covers that subset and refuses
  the rest.

**C2. Init in G, and checked.** `apps/init.c` is 3,611 lines of C and
holds every root capability, and with B1 it decides which data a cell
gets. It is one single-threaded cell, which is what G is for. G cannot
start a cell yet: `lang/sys.c` has no System capability, so
`CELL_START`, `CELL_STOP`, `HALT` and `INSPECT` are not in its surface.
Once init is in G, C1 covers it too. What to prove of it first is B1's
table: a name always gets the same spaces, and two names never share
one.

## Decisions

Decided on 2026-11-29:

- Track A first.
- Verification and fuzzing run on occasion, and their tools are
  optional.
- The invariant test runs in `gmake` and gates `sv`'s link.
- G is the destination, for `sv` and for init.
- B1: the starter decides which data a cell gets. It lands in
  `apps/init.c` first and is ported with init (C2), and its ABI, as B1
  writes it, is approved for implementation.

Open:

1. **Lean for the rules, and no checker of today's C.** Recommended, and
   what this plan assumes. A bounded checker is tried once, in C0, on
   the C that G emits.
2. **The Lean model in the tree**, maintained, where Playbit's practice
   elsewhere is a proof made on demand and kept out of the repository.
3. **Where the occasional runs happen.** A nightly run on the test Mac is the
   obvious place for the fuzzer, with the corpus kept under `_build/`.
4. **Its place in docs/project.md section 6**, and its name.

## Not in this plan

- Linux stays trusted, and it is far larger than `sv`.
- A proof that the code is the model. Conformance runs and review stand
  in for it. Named debt: a difference no stream reaches is not found.
- The lock, the futex wakes and the threads. The model is sequential but
  for the begin and end pairs of A4. Named debt: a race in the shell is
  outside every check here, and the cure is a checker that runs threads.
- The port of `sv` to G beyond C0's trial, and the shell in any form.
- `sv` inside the Linux kernel. A doorbell is two pipe exchanges today,
  22 µs, and would be a trap there. Against it: Linux's interfaces
  inside the kernel change with every release where its system calls do
  not, and `sv` runs on two kernels with the Pi's to come; code there is
  GPL-2.0-only, as `linux/task-map.inc` is; a fault in the shell would
  be the kernel's;
  and on seL4 the supervisor is a server outside the kernel. Garden's
  way so far is a small mechanism in the kernel where a measurement
  shows the boundary to be the cost, which `linux/task-map.inc` is, 118
  lines. The core has no host call, so only the shell would ever move,
  and the question can wait for a measurement that asks it.
