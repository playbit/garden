# Data stacks in the cell runtime

Compiled Garden code can grow a value without moving it or checking its
capacity on each store. Each data stack has a fixed address and a guard.
A touch outside the current grants asks Bedrock for backing RAM.
Within a grant, Linux handles page faults directly. The value layout and the compiler's stack assignment are described
in [docs/lang.md](lang.md), section 3.
The [live-value proposal](lang_plan.md#data-stacks-for-live-values)
changes when a cell assigns a stack number. It keeps the mapping and
reclamation rules below.

## 1) The layout

Stack `k` starts at `SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE`,
1 TiB + 4 GiB × `k`, in the volatile half of the 48-bit process address
space. The first 2 GiB are usable and the next 2 GiB are the guard. Even
a store to the last byte of an element as wide as the stack cannot skip
the guard if its first byte is inside the stack. There are 64 stacks.
The fixed native call stack has a separate guard below it.

```mermaid
flowchart LR
  RAM["Cell RAM after .bss"] --> Pool["Page pool"]
  Pool --> D["Directory pages"]
  Pool --> P["Data pages"]
  P -->|Bedrock grants a range| S["Stack 0, 2 GiB"]
  S --- G["Guard, 2 GiB"]
  G --- T["Stack 1, 2 GiB"]
```

## 2) The directory

The runtime records the backing RAM address of every mapped page so
`trim` can give it back. Each stack has 1,024 directory pointers in
zero-initialized `.bss`. Each refers to a group of 512 stack pages,
2 MiB. The first touch in a group takes one directory page from the
pool and clears it. Each nonzero entry is the address of a data page.
The kernel owns the process page tables. Writing an entry in the
runtime's directory has no effect on what the task can access.

## 3) The pool

`cell/stack.c` takes pages in increasing address order from the end
of the binary's `.bss`. It skips the 2 MiB block holding the native
stack's guard, stack, completion queue, boot info and ring. The linker
reserves at least 512 KiB between `.bss` and that block.

The runtime takes returned pages first, in reverse order of their
release. The free list lives in the returned pages themselves. Data
pages can contain previous values from this cell. The allocator clears
each directory page before interpreting any of its entries.

Coroutine frames come from the same frontier. `cell_pool_run` hands
out a run of fresh, zero pages and asks Bedrock for each RAM unit it
reaches before returning. A run never takes returned pages and is
never given back. The compiled runtime keeps each root's freed frames
on a list for that root's next `spawn coro`.

## 4) The fault path

Linux delivers a fault outside the current grants to the launcher on
an alternate stack. The runtime checks the stack and chooses backing
from its pool. An isolated touch, including the first page in a new
directory, asks for a single page. When the next fault continues at the
end of a mapped run in that directory, the runtime offers contiguous
backing up to the next 1 MiB stack boundary. It uses RAM already
committed to the cell. A later fault can request the next RAM unit.

`STACK_MAP` uses the fault handler’s own slot, leaving application ring
requests pending. Bedrock checks the whole requested stack range
against the guard and returns the number of pages granted. Linux installs
translations within that range on demand. The directory records each
granted alias so even an untouched tail can be trimmed.
An allocation refusal reports the stack number and byte offset. An
access in a guard or undeclared stack ends the cell with a fault record.

A trim asks Bedrock to revoke a whole range with `STACK_UNMAP` and waits
for the reply before recycling any of the backing pages. The range
can contain holes. The runtime then releases the mapped pages and
returns each empty directory page.

When a coroutine releases its stacks, it offers their whole mappings.
A new coroutine reserves stack numbers without claiming the mappings.
On first use, a growable buffer declared directly as an empty buffer
can reuse the mapped suffix when its elements are stored inline. This
includes records containing references. A buffer that owns slice storage
uses the eager path. Before an append writes into a new page, it
claims through the last byte of the new element. A write within an
already claimed page needs no update. An ordinary whole-buffer overwrite
first revokes the unused suffix. Other initializers and layouts use the
eager path, keeping only an immediately written header page. A deferred
destination releases the previous range. When an eligible coroutine-local
buffer leaves scope, the cell offers its whole mapping by publishing a
zero-page prefix in the ring. Publication needs no doorbell. A borrow
or value still used by the enclosing statement keeps its storage through
that use. When the checker joins several possible roots at one result,
it can conservatively keep other in-scope buffers through that use.
A stored tuple owns its variable-size fields. A borrowed field can still
point into a buffer, including through another tuple or option. In a
program that binds tuples carrying stack pointers, the compiler
conservatively keeps possible source buffers until stack reuse or
coroutine retirement, even when a field has been copied.
A buffer returned on its own stays live until the awaiter copies it or
the task is discarded. Explicit `trim` revokes at once.

## 5) The API

- `cell_stack_count` is the number of stacks the program declares. The
  compiler supplies it. A C program can define it, with zero the default.
- `cell_stack_base(k)` returns the address of a declared stack.
- `cell_stack_trim(k, top)` keeps bytes below `top`, rounding up to a
  page. Passing zero releases the entire stack. A subsequent touch can
  map it again.
- `cell_pool_free()` counts pages the allocator can hand out, including
  RAM for which Bedrock will still have to grant room.

## 6) The Bedrock boundary

Stack VAs and backing addresses are untrusted arguments. Bedrock
validates the destination against the usable stack ranges and the source
against the cell's own committed RAM. The task cannot install Linux
mappings directly. Once Bedrock has revoked an alias, the Linux kernel
enforces its removal even if the cell ignores its runtime directory.

Bedrock grants additional RAM in order, subject to the slot's
share and the machine's room. A request for an already committed unit
can arise when the program has touched it directly before the stack
allocator reached it. A request for a unit past the next one is refused.

Each live 4 KiB alias costs the owning slot 16 KiB for Linux mapping
metadata. Bedrock checks machine headroom for that amount before
the grant. It allows 4 KiB for mapping records and keeps 12 KiB promised
for the three page tables a later access can need beneath the task's root.
The charge is conservative for adjacent pages, which can share records
and tables. Counting every alias alike lets Bedrock keep one count
per cell. For example, a 1 MiB grant reserves 4 MiB
of the slot’s share for aliases in addition to its backing RAM. An
untouched tail is charged until trim, eviction or exit. This can reduce the room
available for other work in the same share. When only part of a grant
fits, Bedrock grants that prefix. A trim releases the charge for
each page the kernel actually unmapped. Ending the cell releases the
rest. Spawned cells draw on their spawner's share.

On a share shortfall, Bedrock checks stacks of stopped cells in that share.
Each stack has one 32-bit word at the end of the ring. Zero closes the
offer. A positive word is one plus the number of prefix pages to keep.
The first 64-byte slot stays at byte 64. The ring holds 1,019 slots and
64 offer words.

Under its lock, Bedrock validates the word, revokes only the offered suffix,
credits the kernel's count of removed aliases and tags that same word as
evicted. The owner can be parked throughout. A cell claims a larger
prefix with compare-and-exchange before writing. If eviction won, the
word still holds the exact cut to recycle. A new fault withdraws any
offer on its stack before mapping new pages. The remaining prefix and
cell-owned backing keep their charges. When another stack needs local
backing, the allocator takes already-revoked pages first. Global machine
pressure alone leaves the offers in place.

```mermaid
stateDiagram-v2
    Active --> Offered: coroutine releases its stack
    Active --> Offered: buffer leaves scope and its value is dead
    Offered --> Tail: next worker initializes an inline-element buffer
    Tail --> Tail: append claims through its last page
    Tail --> Active: entire old range claimed or unused tail trimmed
    Tail --> Offered: buffer leaves scope and its value is dead
    Offered --> Evicted: stopped owner and share needs quota
    Tail --> Evicted: revoke only the unused suffix
    Evicted --> Active: owner recycles backing above the recorded cut
```

## 7) Measurements

`tests/stack` grows two independent stacks, checks their contents,
trims and regrows them, and checks the pool counts. On the M5 Max, range grants reduced
median growth by 1 MiB from 7.677 ms to 0.273 ms on a fresh stack and
from 7.380 ms to 0.205 ms on recycled RAM. The timed warm loop took five grants. Linking the Instance
inspection buffer changed the layout of recycled pages and reduced that to four. See [stack range grants](measurements/stack-range-grants.md)
for the alternating runs and [stack growth costs](measurements/stack-growth-costs.md)
for the grant traces and a 5,000-record append.

[Inactive coroutine stacks](measurements/idle-coroutine-stacks.md) measures
repeated creation with retained mappings, bytes cleared on reuse, and the
quota a sibling can reclaim while the owner waits. [Stack evictions in
the ring](measurements/coroutine-stack-ring.md) compares the two mask
placements on the same Mac. [Releasing the previous coroutine’s
tail](measurements/coroutine-stack-quota.md) measures first-use reclamation,
its effect on repeated small and large workers, and the quota available
while a smaller invocation waits.
[Reclaimable live tails](measurements/live-coroutine-tails.md) compares
warm appends on all three policies and measures the quota released by
evicting a live buffer’s unused suffix.
[Scope-exit offers](measurements/coroutine-buffer-scope.md) measures the
whole-buffer offer when a worker parks after its local buffer dies.
