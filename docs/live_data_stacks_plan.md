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

**Pages.** Giving a stack back also sets its bit in `cell_stack_freed`. Before
the cell sleeps, and before its pool asks for RAM, it offers the pages of
those stacks to Bedrock. A stack reused before that keeps its pages, with
no call to Bedrock. The mapping protocol is unchanged ([Data stacks](stacks.md)).

**Running out.** The claim ends the cell and says where:

```text
stacks: all 64 hold a value at f64, statement 1
```

It can come after visible effects. The compiler still refuses more than 64
globals on stacks, and one function that holds more than 64 values.

A measured peak covers only the schedules that ran. Before production, a
program that must not run out needs a bound that holds for every schedule.

**Warm reuse.** `cell_stack_activate` keeps up to four pages of the value
before, and withdraws an offer that Bedrock has not used without a call.
A destination in a coroutine still keeps no pages, since it can wait for
long before its first write.

## Native G

The native compiler already numbers a function's stacks as a stack of its own:
a scope's bindings are below the temporaries of its statements
(`placement.uses`, `source.homes`). The numbers stay. What changes is what
one means.

| Today | Here |
|---|---|
| Home `h` is stack `base + h`, base a constant or the task's | Home `h` is an entry of a map in the function's frame: the claimed stack, or none |
| `app_stack` and `app_place` take a number | They take the entry, and claim when it holds none |
| Nothing is given back before a coroutine ends, except a buffer at the end of a unit block | The end of a statement or scope gives back every entry above its mark |
| A call's result lies above the caller's stacks | The callee leaves the result's stacks in `app_kept`. The caller's statement takes them into an entry of its own depth |
| `spawn coro` finds a run of `need` stacks | The task owns the stacks of its arguments and then of its result |

A coroutine has a machine stack of its own, so its maps need no heap frame.

## Steps

1. **C path.** Claims and releases in the emitter. *Works on the cases below.*
2. **Compare every program** built by both compilers: output, size, speed.
3. **Native G.** The same rules in `src/sys/compiler`, also from source.
4. **Decide** from the measurements.
5. **Switch**, and delete whole-graph placement, held-across-wait offsets,
   per-root needs, consecutive-run searches and relative bases together.

Releasing a call's temporaries when the call returns, rather than when the
statement ends, is a later step with its own comparison.

## Reproduce

Needs a finished `gmake` in this worktree.

```sh
gmake _build/lang
tools/build-app.sh tests.live_parked.main
./run.sh _build/tests/live_parked.g.bin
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

Still to cover: warm reuse against a sibling's quota, and every case under
native G, also compiled from source.
