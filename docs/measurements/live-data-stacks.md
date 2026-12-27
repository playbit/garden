# 2026-12-27, stacks claimed by live values, slots, time and size

A value [takes its data stack when it is made](../stacks.md#5-which-stack-a-value-takes)
and gives it back when its lifetime ends. Before, the compiler gave each
variable a fixed stack and each coroutine a range of them for life. Both
builds have the same programs. *Before* is `fca2cc28c`, *after* the branch
that carries this entry.

Times are from the [M5 Max Garden VM](README.md#november-2026-mac-setups)
under other people's builds (load 15 to 50), so they are the least of all
rounds, with the builds taking turns. Sizes and Home are from a Mac mini.
*C* is a program built through the C path, *G* one from the native compiler.

## Stacks held at once

| Program | Reserved before | Most held at once |
|---|---:|---:|
| `sys.fs.main`, nine sessions waiting | 62 | 42 |
| `sys.home.drawings.main`, six drawings, Clock and Appearance | 53 | 14 |
| The same, highest while they open | 57 | 25 |
| `tests.live_chain`, 65 functions with a buffer each | refused | 1 |
| `tests.live_parked`, 65 workers waiting | refused | 3 |

The filesystem service passes `tests/fs-wait.py` with 20 of the 64 stacks
out of reach, from either compiler. With 24 it ends at
`snapshot:9 all 64 data stacks hold a value`.
[tests.fs_tight](../../src/tests/fs_tight.g) keeps 16 out of reach.

Home's counts are from a build that printed the bits set in
`cell_stack_used` as `tests/home-settings.py` ran. The numbers before are
[main's own](home-documents.md#data-stacks). Up to its first drawing,
Home peaks at 18 stacks from the C path and 15 from the native compiler.

## Loops

`tests.live_bench`, nanoseconds a turn, the least of eight boots of 15
rounds. Taking or giving back a stack is a call of about a nanosecond.
Inline it made programs a tenth larger.

| | C before | C after | G before | G after |
|---|---:|---:|---:|---:|
| Call without a stack | 0.27 | 0.24 | 0.93 | 0.94 |
| Buffer local | 1.87 | 2.19 | 3.02 | 5.05 |
| Buffer result, copied | 2.54 | 5.86 | 5.82 | 9.28 |
| Record result, read | 8.18 | 15.39 | 27.60 | 24.20 |
| Spawn and await with a buffer | 13,050 | 25.3 | 61.7 | 61.9 |
| Buffer result, copied in a coroutine | 2.64 | 5.61 | 6.07 | 7.47 |
| 64 KiB buffer, then a small one | 4,781 | 3,178 | 6,009 | 5,882 |

A buffer a function returns costs 2 to 7 ns more. The C path copies it out
of the callee's stack, where the compiler used to let the callee write into
the caller's.

## Compile time

The native compiler, built through the C path, on one source tree. Least of
the rounds in milliseconds.

| Program | | Parse | Check | Code |
|---|---|---:|---:|---:|
| `sys.home.main` | before | 68.5 | 274.5 | 278.3 |
| | after | 68.6 | 283.7 | 290.1 |
| `sys.fs.main` | before | 18.8 | 69.1 | 106.5 |
| | after | 19.4 | 76.7 | 101.3 |
| `tests.compiler.scan.main` | before | 69.0 | 180.1 | 278.4 |
| | after | 67.6 | 198.2 | 263.2 |

SIZES

HOME

## Run it again

```sh
tools/build-app.sh tests.live_bench.main
./run.sh incognito=1 _build/tests/live_bench.g.bin
python3 -B tests/compiler/build.py tests.live_bench.main
./run.sh incognito=1 _build/native/programs/tests.live_bench.main.bin
python3 -B tests/fs-wait.py
```

To compare with *before*, copy `src/tests/live_bench.g` into a checkout of
`fca2cc28c`. Its native programs need `tests/compiler/build.py` copied too.
