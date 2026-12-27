# 2026-12-27, stacks claimed by live values, slots, time and size

A value [takes its data stack when it is made](../stacks.md#5-which-stack-a-value-takes)
and gives it back when its lifetime ends. Before, the compiler gave each
variable a fixed stack and each coroutine a range of them for life. Both
builds have the same programs. *Before* is `fca2cc28c`, *after* the branch
that carries this entry.

Times and sizes are from an idle M4 Pro Mac mini, the least of all rounds,
with the builds taking turns. The counts of stacks held are from the
[M5 Max Garden VM](README.md#november-2026-mac-setups). *C* is a program
built through the C path, *G* one from the native compiler.

## Stacks held at once

| Program | Reserved before | Most held at once |
|---|---:|---:|
| `sys.fs.main`, nine sessions waiting | 62 | 42 |
| `sys.home.drawings.main`, six drawings at rest | 53 | 14 |
| The same, highest while they open and close | 57 | 25 |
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
| Call without a stack | 0.27 | 0.27 | 1.11 | 1.11 |
| Buffer local | 1.85 | 1.99 | 2.98 | 4.75 |
| Buffer result, copied | 2.17 | 9.32 | 6.73 | 9.54 |
| Record result, read | 8.31 | 19.12 | 32.19 | 26.01 |
| Spawn and await with a buffer | 12,466 | 27.2 | 84.7 | 65.0 |
| Buffer result, copied in a coroutine | 2.73 | 9.08 | 7.01 | 8.24 |
| 64 KiB buffer, then a small one | 4,502 | 3,038 | 7,389 | 7,384 |

A buffer or record that a function returns costs 6 to 11 ns more in C. It is
copied out of the callee's stack, where the compiler used to let the callee
write into the caller's. Native G takes the callee's stack over and pays 1 to
3 ns for a buffer. A spawn in C no longer asks Bedrock for pages each time.

`tests/hello` takes no stacks. Eight alternating pairs measured
1,028 → 1,026.5 ns synchronous and 5 → 5 ns batched, medians, and its G twin
1,028 → 1,028.5 and 5 → 5.

## Compile time

The native compiler, built through the C path, on one source tree. The least
of six rounds, in milliseconds.

| Program | | Parse | Check | Code |
|---|---|---:|---:|---:|
| `sys.home.main` | before | 90.7 | 368.9 | 275.9 |
| | after | 90.9 | 380.3 | 271.7 |
| `sys.fs.main` | before | 18.5 | 70.7 | 99.1 |
| | after | 18.6 | 72.2 | 99.1 |

One compiler cell built all 327 programs of the tree one after another. The
one before ran out of the VM's memory at the 138th.

## Size

Bytes of the binaries of one source tree.

| | Before | After | |
|---|---:|---:|---:|
| C, 327 programs | 88,513,048 | 90,745,372 | +2.5% |
| `sys.fs.invite.main`, the most | 1,069,060 | 1,234,004 | +15.4% |
| `sys.gateway.main` | 413,572 | 465,196 | +12.5% |
| Native G, 326 programs | 82,540,460 | 82,330,332 | −0.3% |
| `tests.compiler.maybe_pack.main`, the most | 31,240 | 33,404 | +6.9% |
| `sys.ap.main`, the least | 624,548 | 450,084 | −27.9% |
| `sys.home.main` | 2,422,176 | 2,353,020 | −2.9% |

C grows where inlined functions return buffers, since each exit gives its
stacks back. Native G no longer has a second copy of a function for each
range of stacks it could be called at.

## Home

Time to the first tree and memory of a fresh offscreen boot, eight of each.

| | Before | After |
|---|---:|---:|
| First tree, median | 505 ms | 512 ms |
| Home's memory, MiB | 160.6 | 136.9 to 138.4 |
| Filesystem service's memory, MiB | 29.4 | 29.1 |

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
