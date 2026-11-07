# Language research: measurements and reasons

Status: working notes, 2026-11-06. [docs/lang.md](lang.md) states the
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
| type | `vec int` | 2 |
| type | `Vec<i32>` | 4 |
| type | `i32[>..]` (goose) | 6 |
| type | `link Node` | 2 |
| type | `Node&<u32>` (goose) | 6 |
| loop | `var items: Item[>..] = []; for i in 0..n { items.push(Item { i, 0.0 }); }` (goose) | 30 |
| loop | `var items = vec Item; for i in 0..n { push items Item { i, 0 }; };` | 24 |
| layout | one function on one line / the same over three indented lines | 14 / 16 |

What the pieces show (`o200k` splits `mul(bob: i32` as `mul` `(b` `ob` `:`
`i` `32`):

1. **A space before a word is free; punctuation glued to a word is not.**
   `(bob` is two tokens, ` bob` is one. Every delimiter that touches an
   identifier costs about a token, and the first letter of the identifier
   can be lost to it. Juxtaposition (`mul a b`) is the cheapest call syntax
   there is, and words as type constructors (`vec int`, `ref Node`) beat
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
  `ref vec Node` parameter) was chosen over Rust's `&mut` at the call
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
- **Demand paging by stage-1 fault** inside the cell: chosen. A cell owns
  its page tables, address space is free, a stage-1 fault is resolved at
  EL1 with no VM exit, and the RAM identity map can keep its 2 MiB blocks
  because a stack's pages are the same RAM pages mapped a second time.
- **Pages per fault**: one to start, so that pages used equals pages
  touched; four if the measured fault cost says so. **Trim** is explicit,
  not automatic on exhaustion, until an app shows it needs otherwise.

## 7) Open measurements

- Anthropic's codec, to settle `int` versus `i32` and `->` versus `=`
  with the real counts.
- The three stack measurements named in lang.md section 3: one page-in
  fault, a first touch that also faults at stage 2 with and without
  pre-population, growing a `vec byte` to 1 MiB.
