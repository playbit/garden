# Data stacks that belong to live values

**Experiment on `claude/live-data-stacks`.** It carries out
[Data stacks for live values](lang_plan.md#data-stacks-for-live-values).
`main` keeps today's placement until the evidence below supports a switch.

A worker that waits for a request and then builds a buffer holds no stack
while it waits. Today `spawn coro` reserves every stack the worker could
ever use at once, as one consecutive range, before it runs.

## What a program does at run time

One word in the cell, `cell_stack_used`, has a bit for each of the 64 stacks.
Making a variable-size value takes the lowest clear bit. The scope or the
statement that owns the value keeps the bit in a mask of its own and clears
it on the way out.

```mermaid
sequenceDiagram
    participant A as fn caller
    participant W as cell_stack_used
    participant B as fn make
    Note over A: let xs = make 7
    A->>W: claim for xs (scope mask)
    W-->>A: stack 0
    A->>B: make 7
    B->>W: claim for its buffer
    W-->>B: stack 1
    B-->>A: pointer into stack 1, g_kept = {1}
    Note over A: statement mask takes {1}, copies into stack 0
    A->>W: statement ends, give {1}
    Note over A: ... reads xs ...
    A->>W: scope ends, give {0}
```

| Rule | Why |
|---|---|
| A binding belongs to its scope, a temporary to its statement | The lifetimes the compiler already checks ([lang/roots.c](../lang/roots.c)) |
| A `while` condition is a statement of its own each turn | Otherwise each turn would claim again |
| A claim comes before the initializer runs | The value is built in place |
| Leaving by `return`, `break` or `continue` gives back every mask it leaves | One path for every exit |
| A scope's value holds the bindings it may lie in or borrow from until the statement that reads it ends | [The holds lang/roots.c records](../lang/roots.c) |
| A call's result keeps the stacks it lies on. The caller's statement owns them | A reference into a callee's locals is already refused |
| `spawn coro` claims only for its arguments | They belong to the coroutine |
| A finished coroutine keeps only the stacks its result lies on | Until `await` copies it or the task is dropped |
| Nothing saves and restores `cell_stack_used` | Other coroutines change it during a wait |

A conditional claim needs no extra bookkeeping, because an untaken branch
leaves its bit clear in the owner's mask. Globals hold their stacks from the
start. Persistent roots, scheduler slots and native stacks are unchanged.

**Pages.** Every wait of the cell offers the pages of the stacks that hold no
value to Bedrock, and so does its pool before it asks for RAM. A freed stack
that held a large value is offered at once. A stack reused before that keeps
its pages, with no call to Bedrock. The mapping protocol is unchanged
([Data stacks](stacks.md)).

**Running out.** The claim ends the cell and says where:

```text
f64:1 all 64 data stacks hold a value
```

It can come after visible effects. The compiler still refuses more than 64
globals on stacks, and one function that holds more than 64 values.

A measured peak covers only the schedules that ran. Before production, a
program that must not run out needs a bound that holds for every schedule.

**Warm reuse.** A new value takes a stack with the last one's pages still
mapped. It keeps those under its fixed part and 16 more. The rest stay mapped
but on offer, so Bedrock can take them when a cell of the same share is short.
A write that could go farther claims its end first. Only three can: a push
into a new page, a copy of more than 64 KiB, and a channel's hand-over of one.
Taking a stack over needs no call to Bedrock. A value that keeps slices behind
it has writers that don't claim, so it unmaps those pages instead. Coroutines
and ordinary calls have the same rule, so `may_wait` is gone from both emitters.

## Native G

Each function has one byte in its machine frame for every value that can own
a stack, its *places*. 0 is none, otherwise the stack's number plus one. The
numbers that `placement.uses` and `source.homes` give a function's values now
index these bytes. A coroutine has a machine stack of its own, so its places
need no other home.

```mermaid
sequenceDiagram
    participant A as caller (places)
    participant R as lang/native/stack.c
    participant B as make (places)
    A->>B: make 7
    B->>R: app_stack &places[0]
    R-->>B: claims stack 0, places[0] = 1
    B->>R: app_leave places, result
    Note over R: result lies on stack 0, so kept = {0}
    B-->>A: pointer into stack 0
    A->>R: app_fill &places[0], pointer
    Note over R: stack 0 is kept and the place is empty:<br/>the place takes it, no copy
    A->>R: app_leave places, no result
```

| Call | What it does |
|---|---|
| `app_stack place` | The place's stack. Claims the lowest free one when the place has none |
| `app_fill`, `app_place`, `app_tuple_part` | The same, then the value. An empty place takes a kept result over |
| `app_stack_idle place` | A scope's buffer ends: give the stack back |
| `app_leave places, n, result, words` | A function ends: give back every place, except stacks that the result's address or words lie on |

A global's place is its number. A call that can claim also passes the function's
name and its statement in two more registers, and the runtime prints them when
all 64 stacks hold a value. Generated code has no check of its own. A task keeps
its arguments' stacks in one mask and its result's in another, and `spawn coro`
reserves nothing. One body serves a function wherever it is called.

A value that is not a scope's buffer keeps its stack until its function
returns. The C path gives a temporary's back at the end of its statement, so
native G can use more stacks at once than the C path does.

## Steps

1. **C path.** Done.
2. **Compare every program** that both compilers build. Done for behavior.
3. **Native G**, from source and from the checked form of
   [export.c](../tests/compiler/export.c). Works.
4. **Measure**: size, speed, stacks in use, pages, build time. *Under way.*
5. **Switch**, and delete whole-graph placement, held-across-wait offsets,
   per-root needs, consecutive-run searches and relative bases together.

Releasing a call's temporaries when the call returns, rather than when the
statement ends, is a later step with its own comparison.

## Reproduce

Check out `claude/live-data-stacks` in a worktree of its own and run `gmake`.
Every program that build makes uses live stacks, Home and the filesystem
included. To build one program again:

```sh
tools/build-app.sh tests.live_parked.main
./run.sh _build/tests/live_parked.g.bin
```

Compile it from source with the native compiler, in a cell:

```sh
python3 -B tests/compiler/build.py tests.live_parked.main
./run.sh _build/native/programs/tests.live_parked.main.bin
```

| Case | Test |
|---|---|
| 65 functions, each buffer built after the next call returned: one stack | `tests.live_chain` |
| 64 live owners, the 65th claim ends the cell and names its place | `tests.live_full` |
| 65 workers parked before their buffers, run one at a time | `tests.live_parked` |
| Early exits, tuples in tuples, scattered free stacks, a late `await`, dropped results, tasks canceled in `recv` and `send`, losing select cases, child cells. Each 100 times in one cell, so a stack lost a turn runs out | `tests.live_lifetimes` |
| Values held across waits, tuples, tasks, select ([PR 857](https://github.com/playbit/garden/pull/857)) | `tests.held_stacks` |

Removing one `g_give` from the C of `live_lifetimes` makes it run out in 10
of 12 tries. `main` cannot run it: `stacks: spawn coro hold needs 1, none left`.

Warm reuse against a sibling's quota is `tests.co_share` and `tests.co_tail`.
`tests.live_tails` writes 256 KiB values over a 24 MiB one, then asks for
nearly the whole share so that Bedrock takes what is on offer. It fails when
any one of the claims is taken out of either runtime.

Native G on `main` refuses three forms that `live_lifetimes` uses: a tuple that
carries a record with borrowed parts, `drop` of a buffer of tasks, and its
select. The rest of that file passes natively with those forms rewritten. The
compiler built by itself this way compiles itself again to the same bytes.
