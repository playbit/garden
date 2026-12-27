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
| The same, highest while they open and close | 57 | 24 |
| `tests.live_chain`, 65 functions with a buffer each | refused | 1 |
| `tests.live_parked`, 65 workers waiting | refused | 3 |

The filesystem service passes `tests/fs-wait.py` with 20 of the 64 stacks
out of reach, from either compiler. With 24 it ends at
`snapshot:9 all 64 data stacks hold a value`.
[tests.fs_tight](../../src/tests/fs_tight.g) keeps 16 out of reach.

The native compiler holds at most 57 as it compiles `sys.garden`, Home's
drawings, the filesystem service, itself or a program of `src/tests`, and 58
when it was built by itself. The suites' driver,
[tests.compiler.scan](../../src/tests/compiler/scan.g), takes four more.

Home's counts are from a build that printed the bits set in
`cell_stack_used` as `tests/home-settings.py` ran. The numbers before are
[main's own](home-documents.md#data-stacks). Up to its first drawing,
Home peaks at 17 stacks from the C path and 15 from the native compiler.

## Loops

`tests.live_bench`, nanoseconds a turn, the least of eight boots of 15
rounds. Taking or giving back a stack is a call of about a nanosecond.
Inline it made programs a tenth larger.

| | C before | C after | G before | G after |
|---|---:|---:|---:|---:|
| Call without a stack | 0.27 | 0.27 | 1.11 | 1.11 |
| Buffer local | 1.86 | 1.99 | 3.35 | 5.07 |
| Buffer result, copied | 2.23 | 9.48 | 7.36 | 9.65 |
| Record result, read | 8.83 | 21.74 | 33.02 | 26.65 |
| Spawn and await with a buffer | 12,182 | 29.3 | 87.9 | 67.2 |
| Buffer result, copied in a coroutine | 2.77 | 9.38 | 7.54 | 8.75 |
| 64 KiB buffer, then a small one | 4,523 | 3,015 | 7,408 | 7,386 |

In C a buffer that a function returns costs 7 ns more, a record 13. It is
copied out of the callee's stack, where the compiler used to let the callee
write into the caller's. Native G takes the callee's stack over and pays 1 to
2 ns for a buffer. A spawn in C no longer asks Bedrock for pages each time.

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
| C, 327 programs | 88,513,048 | 90,723,180 | +2.5% |
| `sys.fs.invite.main`, the most | 1,069,060 | 1,233,700 | +15.4% |
| `sys.gateway.main` | 413,572 | 465,692 | +12.6% |
| Native G, 326 programs | 82,540,460 | 82,381,180 | −0.2% |
| `tests.compiler.maybe_pack.main`, the most | 31,240 | 33,540 | +7.4% |
| `sys.ap.main`, the least | 624,548 | 450,308 | −27.9% |
| `sys.home.main` | 2,422,176 | 2,353,244 | −2.8% |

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
