# 2026-11-16, lang: the order of evaluation, the programs' machine code and a coroutine round trip

The emitter's order of evaluation (docs/lang.md 2, "The order of
evaluation") reads an operand into a temporary before a later operand
that may run code. It also takes an index, an assignment's place and a
push's slot after the parts that may change them, and checks each
element of a `for` over a buffer against its length. This entry says
what that costs. It was measured on the usual machine, one boot at a
time, each on a clone of the store (`incognito=1`). Before is `main`:
at `7b363710` for the machine code, at `55bcfd87` for the round trip
below. Its binaries were built from the C its own `lang` emitted. After
is this change on the same base. The pairs were booted turn and turn
about.

## The machine code

Each of the 40 programs' C, from `main`'s `lang` and from this change's,
was compiled with the cell flags (`_build/app.env`). The objects'
disassembly was compared.

| | programs |
|---|---|
| the same machine code | 26 |
| other machine code | 14: `apps.compositor`, `tests.actors`, `tests.clicker`, `tests.fetch`, `tests.framebuffer`, `tests.gpugradient`, `tests.linkbench`, `tests.names`, `tests.ping`, `tests.pingpong`, `tests.slicebench`, `tests.spawncount`, `tests.wgpubench`, `tests.wgputest` |

The C changed in most of the 26 too. In every program, the prelude's
`printint` now checks `buf[i]` after `digit` is called. A `for` over a
buffer gained its check, as in `tests.grow`'s timed loop; clang folds
that check away where the body stores to nothing, and those programs'
machine code is the same.

Twelve of the others are coroutine roots, or the compositor and the
`wgpu` library. In a coroutine root every temporary is a field of the
frame (lang/emit.c, `cvar`), so clang keeps its store. The other two
build records that hold slices: `tests.names`, and `tests.slicebench`,
whose only changed function is `copies`, in the loop that builds the
records before the timed copy.

`tests.slicebench`'s numbers are `main`'s. Three boots of each build ran
turn and turn about:
- This change's last two boots fall within the spread of `main`'s three,
  to 0.1 ns a call or a record.
- One line is outside it: 44.8 ns on one boot for the 4 KiB `arr byte`
  argument, against `main`'s 44.1 to 44.4. That code is the same as
  `main`'s.
- This change's first boot was slower in every line, the unchanged code
  too, which is the Mac's load in that sitting.

## A round trip between two coroutines

`tests.pingpong` passes 1,000,000 values between two coroutines in one
cell. Its loop is `sum = sum + try recv brx`, and `sum` is now read into
a frame field before the `recv`. `may_run` counts a suspension as code
that may run, and it cannot see that no other coroutine reaches the
local `sum`. The table is ns per round trip.

| boot | before | after |
|---|---|---|
| 1 | 19.26 | 19.57 |
| 2 | 18.34 | 19.41 |
| 3 | 19.87 | 19.71 |
| 4 | 18.43 | 19.52 |
| 5 | 18.77 | 20.33 |
| 6 | 20.21 | 20.14 |
| median | 19.02 | 19.64 |

After is 0.6 ns longer, 3%, slower in four of the six pairs and within
0.2 ns in the other two. That is the price of the copy. Removing it
would need the emitter to know that nothing reaches a local, which
neither the emitter nor `may_run` knows.

Before ran 1.3 to 2.2 ns above the 16.7 to 18.0 of
docs/measurements/lang-a7-actors.md, on the same code: the Mac was
busier. Compare the two columns, not this sitting with that one.

## The ring

`tests/hello`, one boot: 32,711 ns per synchronous round trip, 38 ns
per batched op, 1,001,037 exits. The ring's path is untouched; the
number is this sitting's load.

Not measured: any other program's time. `tests.ping`, `tests.wgpubench`
and the compositor printed their own times on one boot each, within the
spread of a boot on this machine.
