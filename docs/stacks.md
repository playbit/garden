# Data stacks in the cell runtime

Compiled Garden code can grow a value without moving it or checking its
capacity on each store. Each data stack has a fixed address and a guard.
A touch outside the current grants asks Bedrock for backing RAM.
Within a grant, Linux handles page faults directly. The language's side,
which values have a data stack and for how long, is in
[docs/lang.md](lang.md#data-stacks).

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

Every wait of the cell offers the pages of the stacks that hold no value,
and so does the pool before it asks for RAM. Publishing an offer needs no
doorbell. A freed stack that held a large value is offered at once.

A new value takes a free stack with the last one's pages still mapped and
needs no call to Bedrock. It keeps the pages under its fixed part and
`CELL_STACK_WARM`, 16 pages, more. The rest stay mapped but on offer. A
write that could go farther claims its end first, with compare-and-exchange.
Those writes are an append into a new page, `encode`, and any copy or received
value that ends past the kept pages. Where it ends counts, since an option's
tag comes before its value.

A value that keeps slices behind it has writers that do not claim. Taking a
stack for one withdraws the offer, which needs no call to Bedrock, and unmaps
only the pages past the ones it keeps. A buffer of such values has its
elements at the start of the stack and what their slices hold from the
middle, 1 GiB further up. The runtime tracks where the pages of each half
end, and keeps 16 pages in the second half as well.
Explicit `trim` revokes at once.

## 5) Which stack a value takes

One word in the cell, `cell_stack_used`, has a bit for each of the 64 stacks.
Making a variable-size value takes the lowest clear bit. The scope, statement
or function that owns the value notes the stack and clears the bit on the way
out, by whichever exit. Nothing saves and restores the word, since other
coroutines change it during a wait.

```mermaid
sequenceDiagram
    participant A as fn caller
    participant H as fn helper
    participant B as fn make
    participant W as cell_stack_used
    Note over A: let xs = helper 7
    A->>H: helper 7
    H->>B: make 7
    B->>W: claim for its buffer
    W-->>B: stack 0
    B-->>H: address in stack 0, which it keeps
    H-->>A: the same address
    Note over A: xs is the value on stack 0
    Note over A: ... reads xs, waits, reads xs ...
    A->>W: scope ends, give stack 0
```

The example shows native G. In the C path `xs` and `helper` each claim a
stack before the call, copy the result there and give the callee's back. A
function's result keeps the stacks it lies on, and the caller owns them from
then on. `spawn coro` claims only for the arguments it copies. A finished
coroutine keeps only what its result lies on, until `await` takes it or the
task is dropped. Globals on stacks hold theirs from the start.

In native G a coroutine's result stays where the coroutine built it. Each
variable-size part of it lies alone on a stack, and the owner of that stack
changes.

```mermaid
sequenceDiagram
    participant A as awaiter
    participant T as task
    participant C as fn worker
    Note over A: let t = spawn coro worker
    C->>C: builds its result on stack 0, scratch on stack 1
    C->>T: ends, keeps stack 0, gives stack 1
    Note over T: holds stack 0 however long it takes
    A->>T: let xs = try await t
    T-->>A: address on stack 0
    Note over A: xs is that buffer and owns stack 0
```

| The task | Who owns its result's stacks |
|---|---|
| Runs or waits | The coroutine's own values |
| Has ended | The task |
| Was awaited | The awaiter. The task's slot is free |
| Was dropped, before or after its end | Nobody. The result's handles are dropped and its stacks given back when both have happened |

An awaiter canceled while it waits gets `None` and owns nothing. If the task
has ended by the time that awaiter runs, it gets the result.

Two forms of `await` still copy. `let r = await t` keeps an option, whose tag
comes before the value, so the value is copied behind it once. `xs = try await t`
copies into the stack `xs` already has, where a `ref` to `xs` still finds it.

The two compilers record ownership in different places.

| | [C path](../lang/cstack.c) | [Native G](../lang/native/stack.c) |
|---|---|---|
| Owner's record | A mask for each scope and statement | A byte for each value in the machine frame, 0 or the stack plus one |
| Binding | Until its scope ends | Until its scope ends |
| Temporary | Until its statement ends | Until its statement or condition ends |
| A call's result | Copied, and the callee's stack given back. A tuple's go with the statement | A new variable takes it over without a copy. An assignment copies it into the variable's stack |
| A task's result | Copied, and the task's stacks given back | Taken over |
| Coroutine | Masks in its frame | Bytes on its own machine stack |

In native G a block that gives a value of variable size leaves its own
stacks to the statement around it, because the value can lie on one.
The [forwarding plan](lang_plan.md#passing-and-returning-values) uses
these same owner records. Passing an address to another function leaves
the slot claimed. Exactly one owner must eventually give it back.

Assigning a whole record or fixed array claims nothing. In both compilers the
new slice elements go behind the old ones on the stack the variable has, so a
slice borrowed before the assignment [keeps its elements](lang.md). The stack
grows by the new elements each time and starts over with the variable's next
lifetime. A whole `buffer` instead starts one half of its stack over.
[Replacing records with slices](measurements/native-record-replacement.md)
measures it.

When all 64 hold a value, the claim ends the cell and names the function and
its statement:

```text
f64:1 all 64 data stacks hold a value
```

## 6) The API

- `cell_stack_count` is the number of stacks the program declares. The
  compiler supplies it. A C program can define it, with zero the default.
- `cell_stack_base(k)` returns the address of a declared stack.
- `cell_stack_trim(k, top)` keeps bytes below `top`, rounding up to a
  page. Passing zero releases the entire stack. A subsequent touch can
  map it again.
- `cell_stack_used` has a bit for each stack that holds a value. The program
  alone writes it. `cell_stack_stale` has a bit for each stack whose next
  value must first call `cell_stack_activate(k, size)`, or
  `cell_stack_held(k, size)` when its writers do not claim.
- `cell_stack_claim(end)` keeps the pages below `end` from being reclaimed.
- `cell_stack_claim_write(start, size)` claims the end of a write that goes
  past the pages every value keeps.
- `cell_stack_withdraw(k)` unmaps what stack `k` has on offer and keeps the
  rest, for a value without claims that takes over a stack in use.
- `cell_stack_offer_free()` offers the pages of every free stack.
- `cell_pool_free()` counts pages the allocator can hand out, including
  RAM for which Bedrock will still have to grant room.

## 7) The Bedrock boundary

Stack VAs and backing addresses are untrusted arguments. Bedrock
validates the destination against the usable stack ranges and the source
against the cell's own committed RAM. The task cannot install Linux
mappings directly. Once Bedrock has revoked an alias, the Linux kernel
enforces its removal even if the cell ignores its runtime directory.

Bedrock grants additional RAM in order, subject to the slot's
share and the machine's room. A request for an already committed unit
can arise when the program has touched it directly before the stack
allocator reached it. A request for a unit past the next one is refused.

Besides its RAM, a stack costs the owning slot what Linux keeps to map it.
Each live 4 KiB alias costs 512 bytes, enough for a mapping record of its
own. The page tables cost 4 KiB each:

- one that all stacks of a cell share
- one for each half of a stack, a GiB, with a live alias
- one for each 2 MiB of a half below its end, but never more than the half
  has live aliases. The end is the furthest that a grant has reached, or
  where a later trim to it began

A 1 MiB stack costs 140 KiB, 12 KiB of it the tables. For a half that is
full from its start the charge for tables is what Linux needs. Holes can
make it larger than the need, never smaller. Bedrock keeps two numbers for
each half, its live aliases and its end, and no count for each 2 MiB.

Bedrock checks machine headroom for the cost before the grant and keeps
the tables promised, since a later access can need them. An untouched tail
is charged until trim, eviction or exit. A buffer of values with slices
can have one in each half. When only part of a grant fits,
Bedrock grants that prefix, or its first page. A trim releases the charge
for each page the kernel actually unmapped, and the tables that the
shorter stack cannot need. Ending the cell releases the rest. Spawned
cells draw on their spawner's share.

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
    Active --> Offered: its value is dead and the cell waits
    Offered --> Tail: a new value takes the stack
    Tail --> Tail: a far write claims through its end
    Tail --> Active: entire old range claimed or unused tail trimmed
    Tail --> Offered: its value is dead and the cell waits
    Offered --> Evicted: stopped owner and share needs quota
    Tail --> Evicted: revoke only the unused suffix
    Evicted --> Active: owner recycles backing above the recorded cut
```

## 8) Measurements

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
[Stacks for live values](measurements/live-data-stacks.md) compares claiming
at run time with placement by the compiler.
[Buffers of records with slices](measurements/held-stack-reuse.md) measures
warm pages in both halves of a stack. [The native service's time](measurements/native-project-open.md)
and [copies of their elements](measurements/native-slice-copies.md) show what
their copies cost native G.
