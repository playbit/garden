# 2026-12-27, awaited results taken over in native G, bytes, stacks and time

`await` hands a finished coroutine's variable-size result to its awaiter with
[the stacks it lies on](../stacks.md#5-which-stack-a-value-takes). Before, it
copied the result behind an option's tag and then into the binding. *Before* is
`d64debb05` with this entry's programs added, *after* the branch that carries
this entry.

[M5 Max Garden VM](README.md#november-2026-mac-setups), native G, Mac target.
The Mac was shared with other builds. Times are therefore the least of 6 boots
of 15 rounds, with the builds taking turns.

Before, native G refused a coroutine that returns a `buffer`. To compare like
with like, *array* returns `arr int`, which its worker copies out of a buffer
at the end. One copy of each count below is that worker's own.

## Bytes copied and stacks held

A result of 1 MiB. A count is of every copy into a data stack, in MiB. *Stacks*
is the most of the 64 held at once. Each form runs in a function of its own, so
that it holds nothing for the next. *Before* is `110805239` here.

| The awaiter | Array before | Stacks | Array after | Stacks | Buffer after | Stacks |
|---|---:|---:|---:|---:|---:|---:|
| `let xs = try await t` | 3 | 3 | 1 | 2 | 0 | 1 |
| The same, 4 turns of a loop | 12 | 4 | 4 | 3 | 0 | 2 |
| `length (try await t)` | 3 | 3 | 1 | 2 | 0 | 1 |
| A function returns `try await t` | 3 | 3 | 1 | 2 | 0 | 1 |
| A coroutine returns `try await t` | 5 | 4 | 1 | 2 | 0 | 1 |
| `if let xs = await t` | 3 | 3 | 1 | 2 | 0 | 1 |
| `match await t` | 3 | 3 | 1 | 2 | 0 | 1 |
| `let a, b = try await t`, two results | 6 | 4 | 2 | 3 | 0 | 2 |
| `xs = try await t` | 4 | 4 | 3 | 3 | 1 | 2 |
| `let r = await t`, then `if let xs = r` | 4 | 3 | 3 | 3 | 2 | 2 |
| `let a, b = await t, u`, then `try` of each | 8 | 6 | 6 | 4 | 4 | 4 |
| Task dropped | 1 | 2 | 1 | 2 | 0 | 1 |

An option that is kept costs one copy at the `await` and one where its value
is read into a binding.

## Memory

A cell that waits after `let xs = try await t`, with a result of 16 MiB, as
`garden cells` gives it. The cell pays for [the units its stacks were
given](../stacks.md), which exceeds the bytes in use.

| | MiB held |
|---|---:|
| Buffer, C backend, which copies it once | 161 |
| Array, native G before | 163 |
| Array, native G after | 163 |
| Buffer, native G after | 83 |

The array's own worker holds two copies of it at its end, so its peak stays.

## Time

`tests.await_bench`, nanoseconds a turn. *Made here* builds the same value
without a coroutine.

| | Array before | Array after | Buffer after |
|---|---:|---:|---:|
| 16 bytes, made here | 37 | 37 | 22 |
| 16 bytes, `let` | 121 | 110 | 98 |
| 16 bytes, `if let` | 111 | 97 | 92 |
| 64 KiB, made here | 11,522 | 12,124 | 10,189 |
| 64 KiB, `let` | 13,698 | 10,325 | 9,525 |
| 1 MiB, made here | 191,620 | 198,241 | 172,220 |
| 1 MiB, `let` | 217,870 | 169,812 | 152,616 |
| 1 MiB, `if let` | 221,320 | 176,166 | 152,937 |

*Made here* is now slower than the coroutine. A loop's `let b = make n` still
copies from its second turn on.

## Binary size

Every program of the tree that native G compiles, 350 of 359, in bytes. The
same nine are refused before and after. *Before* is `bdeb7584c`.

| | Before | After |
|---|---:|---:|
| All 350 | 94,514,204 | 94,494,780 |
| `sys.home.main` | 2,414,556 | 2,413,900 |
| `sys.ap.main` | 454,916 | 454,244 |
| The compiler, `tests.compiler.scan.main` | 2,119,716 | 2,125,796 |

43 programs are smaller, by 672 bytes at most. Five are larger.

## Run it again

```sh
gmake native-seed
python3 tools/native-build.py --tree src --out _build/native/programs tests.await_bench.main
./run.sh incognito=1 _build/native/programs/tests.await_bench.main.bin
```

For the counts, add the length to a counter in `app_stack_copy` and the bits
set in `cell_stack_used` at each claim.
