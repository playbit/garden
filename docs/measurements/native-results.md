# 2026-12-27, native G results left where they lie, copies, stacks and time

In native G a [function's result](../stacks.md#5-which-stack-a-value-takes)
now stays on the stack it was built on, through a `return`, each arm of a
choice, a tuple and a `let`. Before, the caller copied a result whenever a
name or an arm stood between two functions. Temporaries give their stacks
back when their statement or condition ends, where many lasted until the
function returned.

*Before* is main at `d33b36613` with this entry's test programs, *after* the
branch at `5625241f3`. Merging [one copy for a written
argument](one-argument-copy.md) afterwards changed none of the counts.
Both are built by the native compiler, which
was itself built through the C path. Everything ran on an M4 Pro Mac mini
(Mac16,11, 14 cores, macOS 27.2) with Garden's Linux 7.3.3 guest and no
nesting. Other work ran on the machine, so times are the least of all rounds
with the two builds taking turns. The counts don't depend on load.

## Copies and stacks

A loop of 1,000 turns over `third`, which returns a buffer of eight `int`s
through three functions. *Copies* is how often the runtime copied a value of
variable size, *stacks* the most held at once.

| Use of the result | Copies before | Copies after | Stacks before | Stacks after |
|---|---:|---:|---:|---:|
| `let x = fill i`, one function | 999 | 0 | 3 | 1 |
| `let x = third i` | 999 | 0 | 3 | 1 |
| `var x = third i`, then `push x 1` | 999 | 0 | 3 | 1 |
| `(third i)[0]` | 999 | 0 | 3 | 1 |
| Three of those in one expression | 2,997 | 0 | 5 | 3 |
| `for y in third i` | 999 | 0 | 3 | 1 |
| Argument of another function | 999 | 0 | 3 | 1 |
| `if … then third i else first i` | 999 | 0 | 3 | 1 |
| A record with a slice, two functions more | 999 | 0 | 3 | 2 |
| A tuple of two buffers, two functions more | 1,998 | 0 | 5 | 2 |
| A record with a buffer, two functions more | 1,999 | 1,000 | 4 | 2 |
| `{ let z = third i; z }` | 1,999 | 1,000 | 4 | 2 |
| `opt buffer`, then `if let` or `try` | 2,999 | 2,000 | 5 | 2 |
| `x = third i` | 1,000 | 1,000 | 3 | 3 |
| `x = note2 i`, a record with a slice | 1,999 | 1,000 | 4 | 3 |
| `let x = same a`, where `same` returns its argument | 1,000 | 1,000 | 2 | 2 |

What still copies:

- An assignment, since a `ref` to the variable must see the new value.
- A result that belongs to someone else, such as an argument, a global or a
  field. The copy is what makes it a value of its own.
- The payload of an option, a variable that a block ends with, and a result
  that a record or `Some` is built around. None is needed. [Next in the plan](../lang_plan.md#passing-and-returning-values).

`tests.held_stacks` holds at most 17 stacks, before 20. `tests.live_lifetimes`
holds 46 both times and copies 600 values, before 1,300.
[One free stack](../../tests/compiler/one_stack.g) is enough for the helpers
in that test. Main ends there with `all 64 data stacks hold a value`.

## Time

A buffer returned through four functions, nanoseconds a turn including
making and filling it. The least of 16 boots of 15 rounds.

| `int`s | Before | After | |
|---:|---:|---:|---:|
| 2 | 24.6 | 22.1 | −10% |
| 16 | 40.1 | 36.7 | −9% |
| 128 | 162.7 | 150.7 | −7% |
| 1,024 | 1,171 | 1,058 | −10% |
| 8,192 | 8,953 | 8,297 | −7% |
| 65,536 | 77,802 | 68,490 | −12% |

`tests.live_bench`, the least of 26 boots of 15 rounds:

| | Before | After |
|---|---:|---:|
| Call without a stack | 1.24 | 1.24 |
| Buffer local | 5.59 | 5.59 |
| Buffer result, copied | 10.07 | 10.10 |
| Buffer result through four functions | 23.89 | 26.03 |
| Record result, read | 26.43 | 28.05 |
| Spawn and await with a buffer | 67.00 | 67.98 |
| Buffer result, copied in a coroutine | 9.15 | 8.28 |
| 64 KiB buffer, then a small one | 8,243 | 8,258 |
| Buffer of a record with slices | 21.41 | 21.43 |

At two `int`s a result depends more on the program around it than on this
change. The four functions take 2 ns more here and 2 ns less in the table
above. In a program with only those two loops, they went from 28.8 to
27.1 ns and the record from 32.5 to 32.9. Taking over a stack costs about
what copying 16 bytes does. The gain is in larger values and in stacks.

## Size and compile time

327 programs of one source tree went from 86,026,696 to 86,111,616 bytes,
+0.1%. Releases at the end of a statement are the added code. The most is
`tests.fs_resolver.main`, 249,112 to 251,032 bytes, +0.8%. Home grew by 1,280
bytes to 2,415,836 and the filesystem service by 2,000 to 1,042,088.

The least of four rounds, in milliseconds:

| Program | | Parse | Check | Code |
|---|---|---:|---:|---:|
| `sys.home.main` | before | 145.6 | 466.8 | 325.2 |
| | after | 144.0 | 473.1 | 336.1 |
| `sys.fs.main` | before | 20.9 | 81.5 | 114.3 |
| | after | 20.8 | 83.6 | 115.1 |

## Run it again

```sh
gmake native-seed
python3 tools/native-build.py --tree src --out _build/programs tests.live_bench.main tests.result_stacks.main
./run.sh incognito=1 _build/programs/tests.live_bench.main.bin
./run.sh incognito=1 _build/programs/tests.result_stacks.main.bin
```

For *before*, copy `src/tests/live_bench.g` into a checkout of `d33b36613`
and build with its `tests/compiler/build.py`.
The counts are from a scratch build whose `app_*` functions in
`lang/native/stack.c` counted claims, takeovers and copies, and printed them
as the cell ended.
