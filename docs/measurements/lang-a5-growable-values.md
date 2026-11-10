# 2026-11-07, lang A5, growable values

The compiler emits the growable and sized values on the data stacks B1
built: a `vec` or `arr` is its length then its elements at the base of
its own stack, reached through a pointer, `push` writes past the length
and adds one with no check, and the tops are kept nowhere, since one
value per stack makes a stack's top the end of its value (docs/lang.md
3, "What the emitter settled"; docs/lang_plan.md A5). Same machine and
image as B1: Apple M5 Max, macOS 27.2, the Garden image under
Virtualization.framework with nested virtualization, our kernel with
4 KiB pages and `thp_anon=2M:always` from `run.sh`; `CNTFRQ_EL0` is
24 MHz, so one tick is 41.7 ns and a per-element number is an average.
`apps/grow.g` takes the numbers, three boots, each image alone in its
boot. Nothing under `cell/` or `sv/` changed, so every C app is the same
image as at B1; `apps/hello.g` ran once since its emitted C changed in
shape (a string literal is now an `arr` header, and `g_write` tests its
address once).

| Measurement | Result, three boots |
|---|---|
| 1,048,576 pushes of a byte on a `vec byte`, on RAM the cell had never touched: 256 page-ins and the host's first touch too | 36,063, 35,628 and 36,339 ticks: 1,503, 1,485 and 1,514 µs; 1.43, 1.41 and 1.44 ns per push |
| the same after `trim`, on the same pages: the 256 page-ins alone | 29,218, 29,068 and 29,116 ticks: 1,217, 1,211 and 1,213 µs; 1.16, 1.15 and 1.15 ns per push |
| the same with the pages mapped (the `var` assigned an empty `vec`, which keeps the pages): the cost of `push` itself | 30,428, 28,678 and 28,980 ticks: 1,268, 1,195 and 1,208 µs; 1.20, 1.13 and 1.15 ns per push |
| 1,048,576 reads by index, a bounds check each | 12,520, 9,241 and 9,268 ticks: 522, 385 and 386 µs; 0.49, 0.36 and 0.36 ns per element |
| 1,048,576 reads by `for` over the `vec`, no check | 8,753, 6,311 and 9,260 ticks: 365, 263 and 386 µs; 0.34, 0.25 and 0.36 ns per element |
| `apps/tree.g`, `apps/memory.g` | the lines at their tops; 36 and 12 exits, 3 and 13 ms wall |
| `apps/hello.g` after, 49,624 bytes | 29,114 ns per sync round trip, 32 ns batched, 1,001,035 exits |
| `apps/panic.g`, `apps/memory`, `apps/readonly`, `apps/stack` | unchanged: the same lines and records as at B1 |

The push loop the compiler emits costs 1.15 ns per push with nothing to
fault: a load of the length, the store of the byte, the store of the
length plus one, and the loop; 1 MiB in 1.2 ms. The 256 page-ins of the
1 MiB are the difference between the fill after a trim and the fill on
mapped pages, and that difference is -50, +16 and +6 µs across the three
boots: B1's 22 to 23 µs for the same page-ins measured alone is inside
the noise of two 1.2 ms loops, so the generated code adds nothing to the
page-in that this program can see, and what it adds is the push itself,
1.15 ns, fifty times the 23 µs over the 1 MiB. The fill on fresh RAM
costs another 290 µs: the pool hands out the pages right after `.bss`,
in the 2 MiB block the image already backed, so there is no 750 µs block
fault, and what is left is the outer hypervisor's lazy backing, about
1.7 µs for every second page (docs/stacks.md 7). The bounds check costs
about a tenth of a nanosecond per element, 0.36 against 0.25 to 0.36 ns,
and nothing in one boot: every check stays, and the removal lang.md 5
allows where a linear fact proves a check waits for a program in which
the check is measurable. `apps/hello` is untouched in `cell/` and on the
ring path, and its numbers are inside M1's range with the same exit
count. The image of a program in the language is 4 KiB larger than at A4
for the same reason every image is since B1 (the page-in's code and the
tables), and within 300 bytes of its C twin.
