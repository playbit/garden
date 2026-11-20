# Language research: measurements and reasons

Status: maintained beside [docs/lang.md](lang.md), which states the
language; this file holds the measurements and the reasoning behind each
decision so that the statement can stay short. The memory model's prior art
is goose (`aardappel/goose`, Apache 2.0); its syntax and Rust's are the
familiar baselines the comparisons below are measured against.

All counts are from OpenAI's `cl100k_base` and `o200k_base` byte-pair
encoders, which agree on every line unless a second number is given.
Anthropic's codec is unpublished; it is the same kind of codec, so the
rankings carry and the counts do not. A measurement with the real one is
the first open item in section 7.

## 1) What the codec sees

| Construct | Rendering | Tokens |
|---|---|---|
| function | `function bob i32 cat i32 = i32 bob * cat;` | 14 |
| function | `fn mul bob int, cat int -> int = bob * cat;` | 14 |
| function | `fn mul(bob: i32, cat: i32) -> i32 { bob * cat }` (Rust, goose) | 21 |
| function | `let mul (bob : int) (cat : int) : int = bob * cat` (OCaml) | 18 |
| function | `int32_t mul(int32_t bob, int32_t cat) { return bob * cat; }` (C) | 21 |
| function | `fn send ch cap Channel, msg view byte, gift opt cap Any;` | 15 |
| function | `fn send(ch: cap Channel, msg: view byte, gift: opt cap Any);` | 18 |
| call | `mul a b` | 3 |
| call | `mul(a, b)` | 5 |
| type | `buffer int` | 2, as `vec int` |
| type | `Vec<i32>` | 4 |
| type | `i32[>..]` (goose) | 6 |
| type | `link Node` | 2 |
| type | `Node&<u32>` (goose) | 6 |
| loop | `var items: Item[>..] = []; for i in 0..n { items.push(Item { i, 0.0 }); }` (goose) | 30 |
| loop | `var items = buffer Item; for i in 0..n { push items Item { i, 0 }; };` | 24, with `vec` |
| layout | one function on one line / the same over three indented lines | 14 / 16 |

Two rows were measured with `vec`, the word `buffer` replaced in A11
(rsms/garden#208, 2026-11-16), and not measured again with `buffer`.
Every rendering in this file was measured with the `;` that ended each
definition and statement then, and is written as it was measured; a
line's end stands for the `;` now (lang.md 2, "Semicolons"; below).

What the pieces show (`o200k` splits `mul(bob: i32` as `mul` `(b` `ob` `:`
`i` `32`):

1. **A space before a word is free; punctuation glued to a word is not.**
   `(bob` is two tokens, ` bob` is one. Every delimiter that touches an
   identifier costs about a token, and the first letter of the identifier
   can be lost to it. Juxtaposition (`mul a b`) is the cheapest call syntax
   there is, and words as type constructors (`buffer int`, `ref Node`) beat
   symbol forms (`i32[>..]`, `Node&<u32>`) by two to four tokens each.
2. **`i32` is two tokens; `int` is one.** The fixed-width names cost a
   token every time they are written. Hence `int`, `byte` and `float` as
   one-token names with fixed widths behind them, and `i32`, `u16`, `f32`
   only where the width matters.
3. **A line break with indentation is one token per line.** Not much, but
   with whitespace carrying no meaning the renderer may choose, and the
   model never makes an indentation error.
4. **Numbers are expensive** (` 0.0` is four tokens with its leading
   space). Hence literals typed by context, so a float field is written `0`.
5. **Names dominate.** `write` is one token, `cell_write` two,
   `scene_node_id` three, and `SceneNodeId` three as well (two under
   `cl100k`): the codec splits at the English words inside a name whatever
   the separator, so a name costs a token per word and only one-word names
   (`Node`, `Rect`, `Event`) are one token.

The canonical rendering (lang.md 2) measured on the five code examples
of lang.md as they were when every statement ended in `;`: in the
hand-written form the document held, as `lang fmt` rendered them then
(one definition per line up to 100 columns, else one statement per
line), and with every block broken one statement per line, the
alternative lang.md section 8 left open then:

| Form | Lines | `cl100k` | `o200k` |
|---|---:|---:|---:|
| hand-written, as in lang.md | 70 | 786 | 784 |
| canonical | 72 | 760 | 757 |
| every statement on its own line | 100 | 783 | 780 |

The canonical form is 3% cheaper than the hand-written one: the blank
lines, the spaces that align trailing comments and a pair of parentheses
precedence makes redundant are what it drops, and nothing it adds costs
more. Breaking every block costs 3% back, one token per line as point 3
says, and the hand-written examples already sat between the two.

**The line's end in the `;`'s place** (lang.md 2, "Semicolons"; Go's
rule) is what the canonical form has now: no `;`, and so a statement a
line in every block of two statements or more, with the 100-column rule
for the rest. It is Go's rule so that no model learns it here. Measured
on the source tree, `src/` as main had it at 5d5d7484 (2026-11-17), 63
files, in four forms of it that are one tree, each rendering as the
others under the formatter of its syntax:

| Form | Lines | Bytes | `;` | `cl100k` | `o200k` |
|---|---:|---:|---:|---:|---:|
| with `;`, a line up to 100 columns: the canonical form before | 7,263 | 297,195 | 4,069 | 88,701 | 88,825 |
| with `;`, a statement a line | 7,612 | 298,579 | 4,069 | 89,021 | 89,144 |
| no `;`, a line up to 100 columns | 7,263 | 293,317 | 191 | 88,539 | 88,660 |
| no `;`, a statement a line: the canonical form | 7,610 | 294,564 | 60 | 88,947 | 89,067 |

The `;` column counts them outside comment lines; 60 are inside
strings, and the 131 more of the third row part two statements on one
line.

- **A `;` at a line's end cost no token.** Both codecs have `;` and the
  line break after it as one token, as the line break alone is, and
  `};` with its line break as one, as `}` with its is. Of the 4,069,
  3,661 ended a line: the first row's tree without those alone is
  88,702 tokens and 88,824, what it was. The 217 before a `}` on its
  line were mostly a token each, and those are what the third row
  saves: 162 tokens, 0.18%.
- **A line costs a token**, its indentation (point 3): the 347 lines the
  canonical form adds, the blocks of two statements or more that stood
  on one line, cost 408 tokens.
- **So the canonical form is 0.28% dearer than the one before**, 246
  tokens of 88,701, and 0.46% dearer than the cheapest of the four. The
  rule was proposed to save tokens, and by these codecs it does not:
  what it buys is a text with no `;` to write or to forget, 0.9%
  fewer bytes, and a statement a line, the diff a reviewer wants, which
  with the `;` would have cost 0.36%.

The saving against Rust-shaped syntax is about a third on signatures, 40%
on calls and 15% on bodies. That is worth having, but it is the third
priority: a syntax the model gets wrong costs a whole retry, so regularity
comes first and familiarity second. The language deviates from ML and Rust
only where the deviation is regular and pays.

## 2) Function syntax

Measured on `mul`, `send` (three multi-word types) and the `Todo` record:

| Parameters | `mul` | `send` | `Todo` |
|---|---:|---:|---:|
| `a int, b int` (chosen) | 14 | 15 | 13 |
| `a int b int` | 13 | 13 | 12 |
| `a: int, b: int` | 16 | 18 | 15 |
| `(a int) (b int)` (OCaml) | 17 | 18 | |
| `(a: int, b: int)` (Rust, with `int`) | 17 | 18 | 17 |

- `name type` with no colon is the cheapest pair there is, and Go's
  `a int, b int` has already taught every model to read it. A colon after
  the name costs a token per parameter and says nothing position does not.
- The comma costs one token per parameter and is the boundary a reader
  needs once types are more than one word: `ch cap Channel msg view byte
  gift opt cap Any` parses, but only by knowing the arity of `cap` and
  `opt`. It also makes an untyped parameter unambiguous: `fn each xs, n int`.
- `->` costs one token over writing `= int body` and keeps the body where
  the eye expects it. Parentheses around the list would cost two to four
  tokens and glue the first name to a bracket.
- A block body costs nothing over a bare brace body: `};` is one token, so
  `fn add text view byte = { ...; };` and `fn add(text: ...) { ...; }`
  both measure 20. `()` for a zero-argument call merges with a following
  `;` the same way.
- A parameter that receives a block is written `keep (fn T -> bool)`; the
  parentheses cost two tokens and keep the block's arrow and the
  function's own apart (19 against 21 with them, but with two adjacent
  arrows).

## 3) `if`, indexing and `panic`

- `if c e1 e2` with no keyword is the cheapest `if` (10 tokens against 12
  for `then`/`else` and 16 for braces, on `if x > 2 ... f x ... g x`), but
  it cannot coexist with application by juxtaposition: in `if c f x g x`
  nothing says where the first branch ends, since `f x g x` is also a
  call. `then` and `else` are one token each, settle it, and are ML's.
- Indexing with a colon (`xs:i`, `xs:i:n`, `xs::n`) saves nothing against
  brackets: `[i` and `];` merge with their neighbors, so `let y = xs[i];`
  and `let y = xs:i;` are both 6 tokens, `xs:(i + 1)` is one more than
  `xs[i + 1]`, and of the three slice forms only `xs:i:n` saves a token
  over `xs[i..n]`. Brackets stay, for the prior.
- `panic` and `abort` are one token each; `panic` is the op's name in
  `cell/sys.h`.

## 4) Names

Names are not compressed or replaced by a table of short symbols, although
they are the largest token cost. A name is where the model's prior attaches
(`push items x` predicts, `push b c` does not); the table would have to be
in context to read anything, which gives the tokens back; and a definition
has to be readable on its own without a lookup, which is what the store's
projection is for. A two-token name used twenty times costs twenty tokens;
one retry costs hundreds. What helps instead: one-word names in the
standard library, and the same convention for apps.

## 5) Binding and references

| Form | Tokens |
|---|---:|
| `let first = ref items[0];` (chosen) | 8 |
| `let first .= items[0];` (goose) | 7 |
| `let first = &mut items[0];` (Rust) | 9 |
| `let x = copy r;` | 6 |
| `cur = next;` / `cur .= next;` | 4 / 4 |
| binary-tree `insert`, whole function, chosen form | 119 |
| the same function in goose's syntax (its README example) | 126 |

- The word costs one token over `.=` per reference taken, which is rare
  next to uses of the reference. `.=` has a wrong prior: in PHP it appends
  to a string. `ref` is the word C# and Rust patterns use, and it is the
  type's name, as `&` is in Rust.
- Type-directed binding (`let` aliases when the initializer is a
  reference, copies otherwise) was chosen over goose's two assignment
  operators because it needs no operator for the common case: a `push`
  that returns a reference, a parameter of reference type, a narrowed
  optional. The one case it hides, copying a value out through a
  reference, gets the word `copy`, so every alias and every whole-value
  copy of a referenced value is visible at the binding.
- Taking the reference implicitly at a call site (`insert items 5` for a
  `ref buffer Node` parameter) was chosen over Rust's `&mut` at the call
  because the signature is where the mutation is declared and reviewed,
  and a forgotten call-site marker is a retry that buys nothing.

## 6) Stacks on a cell: what was weighed

- **Fixed pre-mapped regions**, the simplest port: carve N regions out of
  RAM at start. With 64 MiB of RAM and ten stacks that is 6 MiB each,
  wasted where unused and too small where needed. Rejected for the design;
  acceptable as a first experiment.
- **Explicit growth checks** in generated code (`if (lim - top < n)`),
  which a Wasm port would need: a compare per push, and the thing the
  memory model exists to avoid. Rejected while the cell has a fault
  handler of its own.
- **Demand paging** was chosen. The original EL1 runtime mapped its own
  stack aliases at first touch. The EL0 runtime asks the supervisor to
  grant them. Its page-in and trim are described in [docs/stacks.md](stacks.md).
- **Pages per fault**: one to start, so that pages used equals pages
  touched; four if the measured fault cost says so. **Trim** is explicit,
  not automatic on exhaustion, until an app shows it needs otherwise.

## 7) Open measurements

- Anthropic's codec, to settle `int` versus `i32` and `->` versus `=`
  with the real counts, and whether a `;` at a line's end is free there
  as it is in the two measured (section 1).

## 8) Low-level code: what was weighed

The original EL1 runtime needed operations a safe language cannot express.
The counts at the time of the research were: `msr`/`mrs` on seven system registers, `dmb`/`dsb`/`isb`
and `tlbi` in four places, `eret` and `wfi`, three volatile pointers at
constant addresses (ring, doorbell, completion queue), five casts between
integers and pointers, seven alignment directives (4 KiB tables, the 2 KiB
vector table, 0x80-byte entries) and four section placements. `start.S`,
`vectors.S` and the table constants in `mmu.S` held its assembly. For the
EL0 runtime’s low-level operations and G’s restrictions, see
[Raw code](lang.md#raw-code).

- **An assembler of our own, as Go has.** Go wrote one because it had its
  own ABI and toolchain and wanted the runtime portable across them. We
  have clang's integrated assembler and lld as build dependencies already,
  the language emits C, and the ABI is C's. An own assembler becomes
  necessary only when a compiler runs inside a toolchain cell, which is
  not a first-version goal. Rejected for now.
- **Keep the runtime in C and assembly** and use the language for apps
  only. The fallback, and what docs/project.md decision 9 says today. Nothing in
  the OS depends on the app language, so it stays true until the compiler
  exists and the `raw` subset is measured against the C it replaces.
- **A `raw` subset emitted as the C compiler's inline assembly**, as Rust
  and Zig do with `asm!` and `unsafe`: chosen as the design. It is cheap
  to implement (the emitted C is the C `cell/` already contains), it is
  quarantined by package and named in certificates, and it leaves the
  first instructions and the vector table in `.S`, where no language
  guarantee can hold anyway.
- Tokens: `raw fn flush = asm "dsb ishst";` is 11; `let r = at 0x43FF0000
  Ring;` is 13 against 20 for C's `volatile struct sys_ring* r = (volatile
  struct sys_ring*)0x43FF0000;`.

## 9) Concurrency: what was weighed

- **Stackful fibers** (Go's goroutines, Lua's coroutines): rejected. A
  suspended function would have to keep its data stacks, and each fiber
  would need a block of stack regions of its own; the one-resizable-on-top
  rule cannot hold with two fibers interleaving growth on one stack.
- **Stackless state machines** (Rust, C#, Kotlin, C++): chosen. The frame
  is a fixed-size value, and a coroutine's variable-size values live on
  data stacks that are its own, taken from a free list at `go` (lang.md
  3), so no two coroutines grow one stack. Goose's own coroutine design
  note reaches the same place for the same reason.
- **A marker on suspending functions** (`async`, `suspend`) versus
  inference: inferred. The suspension points
  in a body are words, so a reader of the body sees them; a reader of a
  signature does not, and `check` says it. The alternative is one more
  word per such function.
- **One channel kind or two.** One: a `chan T` is a capability to an
  `sv` Channel whether its peer is a coroutine in this cell or another
  cell. The cost is a ring op per in-cell message, batched by the
  compiler; an in-cell fast path is an optimization once measured, not a
  second kind with its own rules.
- **Go's semantics.** Chosen over a `channel T` of two ends, which is what
  `CHANNEL_CREATE` made: Go's one shared object with any number of senders
  and receivers, unbuffered rendezvous or a buffer set at creation,
  closing, `for` over a channel and `select`, with one difference: a value
  is copied on send. The reasons: the semantics are the most widely known
  of any channel model, so every model's prior is right; one object avoids
  the pairing mistakes of ends; and copying is the memory model's rule
  anyway. A `transfer` that moves a value's pages without copying is noted
  for later. The ABI consequence: `sv`'s Channel is a mailbox (one queue,
  N holders, buffer size at creation, a "taken" event).
- **The handles' names.** A channel's two handles (lang.md 4) are
  `wchan T` and `rchan T`, the write end and the read end, rather than
  `tx T` and `rx T`. A type word always follows a space, and there
  ` wchan` and ` rchan` are two tokens each in both codecs (` w` `chan`,
  ` r` `chan`), where ` tx` and ` rx` are one. The
  shorter ` wch` and ` rch` are two as well (` w` `ch`, ` r` `ch`); `rch`
  is one token, and `wch` one under `o200k`, only at the start of a text,
  where a type word never stands. So `src rchan int` is 4 tokens against
  3 for `src rx int`.
- **Failure.** `try send ch 3;` is 6 tokens against 7 for Rust's
  `send(ch, 3)?;`; `if let n = recv ch then f n else break;` is 12 against
  15 for a `match` on the option and 16 for Rust's. The rule that a `bool`
  or `opt` result cannot be discarded is the whole of "error handling must
  be explicit": one rule, checked everywhere, no annotation.
- **Starting work.** `let a = go fetch url;` is 8 tokens; Go's bare `go
  fetch(url)` is 4 but returns nothing to await, which is the footgun
  structured concurrency exists to close.
- **Comments.** `--` and `//` both cost one token; `--` is the sketch's
  convention and the language has no `--` operator, so the only cost is a
  space in `a - -b`.
- **Shared persistent memory between a cell and the one it spawns** is
  the one data race the model would allow. Left out: a spawned cell gets
  what it is passed, and write rights to an object are exclusive, which
  `sv` must enforce.
