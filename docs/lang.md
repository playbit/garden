# The Garden app language

Status: sketch, 2026-11-06. Nothing is implemented and the language has no
name yet. idea.md section 7 keeps the app language open until there is a
second app; this is what that language is if it is ours. This file states
the language; the measurements and the reasons behind each choice are in
[docs/lang_research.md](lang_research.md).

## 1) Principles

- **Written by models, reviewed by people.** One way to write each thing.
  Whitespace carries no meaning. One canonical rendering, produced by the
  store, is the only form a model sees.
- **Familiar where it is free, cheap where it is measured.** ML and Rust
  shapes wherever they cost nothing; every deviation is regular and was
  measured in tokens.
- **No heap.** Memory is a fixed number of data stacks assigned by the
  compiler. References have static roots and never dangle. Data is laid
  out inline with no pointers, so a value is its own serialized form.
- **The compiler proves, and there is no escape hatch.** `assert` is a
  fact and a check. No `unsafe`, no trusted clause, whole-program only.
- **The source of truth is a graph.** Text is its projection.

## 2) Syntax

Every definition and every statement ends in `;`. Blocks are `{ ... }` and
are expressions. The parser accepts any whitespace; the renderer emits one
definition per unit, on one line up to 100 columns, otherwise wrapped at
statement boundaries with two-space indentation.

### Lexical

- Words: `[a-z][a-z0-9]*` for values, functions and primitive types;
  `[A-Z][a-z0-9A-Z]*` for user types and variant constructors.
- Keywords: `fn type rec enum global persist let var ref copy if then else
  for in loop while break continue return from match assert panic`.
- Literals: integers and decimals with no suffix, typed by context, so a
  float written `0` is fine; `"..."` is an `arr byte`; `true`, `false`.
- Comments: `// ...` to end of line. In the store a comment is a field of
  the definition it precedes.
- Names: one word where possible. The standard library's are.

### Types

Type constructors are prefix words with fixed arity, so a type ends where
its last argument ends and needs no brackets:

```
int byte float bool            one token each: i64, u8, f64, one byte
i8 i16 i32 u16 u32 u64 f32     the narrow widths, where the width matters
Name                           a rec or enum
fix 4 int                      fixed array, inline
arr byte                       sized at construction, then frozen, inline (length prefix)
bound 64 byte                  inline capacity of 64; grows and shrinks within it
vec Item                       grow-only: the common array; references into it stay valid
view byte                      a slice (data, len) into something rooted
ref Item                       a reference with a static root
link Node                      a relative reference: an offset inside the same array or pool
opt link Node                  nullable; opt applies to ref and link
packed Shape                   an enum stored at the size of each value's own variant
cap Channel                    a capability handle of a kind: Memory, Channel, Any
```

Storage rules: a value is laid out inline and contains no pointers; a
`vec` of variable-size elements (one with an `arr` field) can be iterated
but not indexed; a `packed` enum can be pointed into but not overwritten;
`bound` keeps a small string inside a record so the record stays fixed-size
and indexable.

### Definitions

A function is `fn name params -> type = expr;`. A parameter is `name type`
and parameters are separated by commas: Go's parameter list without the
parentheses. A record's fields and a variant's fields are written the same
way. The result type follows `->` and is omitted when there is none. The
body is always one expression after `=`. The renderer puts a record of
more than three fields one field per line.

```
type Item = rec id int, w float;
type Todo = rec done bool, text bound 64 byte;
type Shape = enum Circle r float | Rect w float, h float | Dot;

fn mul a int, b int -> int = a * b;
fn area s Shape -> float = match s { Circle r => 3.14 * r * r; Rect w h => w * h; Dot => 0; };
fn send ch cap Channel, msg view byte, gift opt cap Any;     no arrow: no result
fn main = { ... };

global count int = 0;                   a global, on a stack of its own
persist doc Doc;                        a persistent root (section 3)
```

An untyped parameter is a generic one, monomorphized at each use. A
function value is passed as a trailing block and is a compile-time entity
that cannot escape; there are no closures and no function pointers. The
parameter that receives a block is declared with a parenthesized `fn` type:
`fn filter xs view T, keep (fn T -> bool) -> vec T`.

### Expressions and statements

```
let x = e;              immutable binding (section "Binding and references")
var x = e;              mutable binding
x = e;  x.f = e;        assignment through a place or a reference
f a b;  f (g a) b;      application by juxtaposition, tighter than operators
clock ()                a zero-argument call; a bare name is never a call
xs[i]  s.w  0..n  xs[i..n]   index, field, range, slice
Item { 1, 0 }           construction, positional; Item { id = 1, w = 0 } named
Circle { 1 }  Dot       variants;  Some e  None  for opt
if c then e1 else e2;   branches are expressions and a block is one; else is optional
for x in xs { };  for i in 0..n { };  loop { break; };  while c { };
match e { Pat a b => e; ... };
return e;  return e from outer;      the latter returns from an enclosing call, checked statically
assert c;               a fact the compiler may use and a check the program keeps
panic "message";        ends the cell with a message, through SYS_OP_PANIC
filter xs { it > 0 }    a trailing block is a function value; params: { a b => a + b }
print "n = " n "\n";    print is the one variadic builtin, statement only
```

Operators and precedence are C's minus the bit-twiddling surprises:
`* / %`, `+ -`, `== != < <= > >=`, `&&`, `||`, with `!` and unary `-`.
Integer arithmetic is checked in debug builds; wrapping is explicit.

### Binding and references

- `let x = e;` and `var x = e;` copy the value of `e`, unless `e` has a
  reference type (`ref T`, `view T`, `opt ref T`), in which case `x`
  aliases what `e` refers to. A reference comes from `ref place`, from a
  call that returns one (`push` returns `ref T` to the new element), from
  a parameter or variable of reference type, from reading a `link` field,
  or from a slice.
- References are transparent: `r.f`, `r[i]` and `r.f = v` reach through.
  `copy r` is the referenced value as a value, which is the only way to
  copy a whole value out through a reference.
- Assigning to a `var` of reference type retargets it when the right side
  is a reference and writes through it when the right side is a value. A
  `let` reference is never retargeted.
- An argument passed to a `ref T` parameter is referenced implicitly; the
  signature is where mutation is declared.
- Every reference has a static root: the variable that bounds its
  target's lifetime. The compiler infers roots and rejects a reference
  that could outlive its root or be stored where it would. A `vec` is
  grow-only, so a reference into it stays valid as long as the `vec` does;
  an operation that shrinks a value invalidates references into it, and
  the compiler treats it as it treats a scope's exit.
- A `link T` field reads as `ref T`, resolved from the field's own
  address. Assigning a `ref T` to it stores the offset; the target must
  lie in the same array or pool, which is checked.
- An `opt` in a condition is narrowed in the branch it guards, and after
  `assert r;`. `match` with `Some x` and `None` also works.
- References are read-write. A read-only form comes with the first API
  that needs one.

The binary search tree in one grow-only array, with 12-byte nodes:

```
type Node = rec key int, left opt link Node, right opt link Node;

fn insert pool ref vec Node, key int = {
  if pool.len == 0 then { push pool Node { key, None, None }; return; };
  var cur = ref pool[0];
  loop {
    if key == cur.key then return;
    let next = if key < cur.key then cur.left else cur.right;
    if next then { cur = next; continue; };
    let leaf = push pool Node { key, None, None };
    if key < cur.key then cur.left = leaf else cur.right = leaf;
    return;
  };
};
```

`cur` is a reference the `push` cannot invalidate, `next` is an `opt ref
Node` that `if` narrows, `cur = next` retargets, and `cur.left = leaf`
stores an offset.

### The ABI, generated

`cell/sys.h` stays the single source of truth. The compiler reads it and
emits the `sys` surface, one function per op, with the ring behind it:

| op | signature |
|---|---|
| `WRITE` | `fn write b view byte;` |
| `EXIT` | `fn exit code int;` |
| `CLOCK` | `fn clock -> int;` |
| `MEM_CREATE` | `fn memcreate size int -> cap Memory;` |
| `MEM_MAP` | `fn map m cap Memory -> view byte;` rooted at the handle |
| `CHANNEL_CREATE` | `fn channel -> Ends;` with `type Ends = rec a cap Channel, b cap Channel;` |
| `MSG_SEND` | `fn send ch cap Channel, msg view byte, gift opt cap Any;` |
| `WAIT` | `fn wait ch opt cap Channel -> Event;` with `type Event = rec from cap Channel, gift opt cap Any, payload arr byte;` |
| `CAP_DROP` | `fn drop c cap Any;` |

Consecutive `sys` calls whose results the program does not read before the
next are pushed and flushed with one doorbell, which is what `hcall_push`
and `hcall_flush` do by hand today.

### Two programs

`apps/hello` as it is today:

```
fn main = {
  write "hello from cell\n";
  let n = 1000000;
  let t0 = ticks ();
  for i in 0..n { nop (); };
  let t1 = ticks ();
  print "sync " ((t1 - t0) * 1000000000 / (hz () * n)) " ns per round trip\n";
  exit 0;
};
```

A cell that answers messages, the M1 shape:

```
type Msg = enum Ping n int | Pong n int;

fn main = {
  let ch = endpoint ();                     the endpoint sv handed this cell at boot
  loop {
    let ev = wait (Some ch);
    match (decode Msg ev.payload) {         decode verifies the bytes before they are a value
      None => panic "malformed message";
      Some (Ping n) => send ch (bytes (Pong { n + 1 })) None;
      Some (Pong n) => { print "pong " n "\n"; exit 0; };
    };
  };
};
```

## 3) Memory: data stacks, roots and persistence

A program has the native call stack, static data and N data stacks, where
the compiler computes N over the call graph. A data stack is a region of
address space with a bump pointer: at most one resizable value is live on
it and it is always on top, so growth is a bump with no capacity check,
nothing ever moves, and a scope's exit frees everything it built with one
store. References carry a static root and may not outlive it. That is the
whole of memory safety: no annotations, no `unsafe`.

A cell owns its stage-1 page tables, so address space is free and RAM is
the budget:

```mermaid
flowchart TB
  subgraph low["TTBR0, volatile: rebuilt on every boot and every hot reload"]
    DEV["0x0900_0000 doorbell, Device memory"]
    RAM["0x4000_0000 cell RAM, 64 MiB, identity-mapped#59; image, native stack, ring, boot info, free page pool"]
    WIN["0x8000_0000 window#59; Memory objects mapped by capability"]
    S0["stack 0 at 4 GiB#59; 1 GiB of VA, one page mapped per first touch#59; the GiB above it is never mapped and is the guard"]
    S1["stack 1 at 6 GiB ..."]
    SN["stack k at 4 + 2k GiB, k < 64"]
  end
  subgraph high["TTBR1, persistent: VA assigned by sv, the same in every cell"]
    P0["persist doc#59; a stack whose pages are a persistent object"]
  end
  RAM -- "page pool backs" --> S0
  RAM -- "page pool backs" --> S1
  RAM -- "page pool backs" --> SN
```

- **Reservation is a page-table entry, not a syscall.** Stack k lives at
  VA 4 GiB + 2k GiB: entry 4 + 2k of the cell's one level-1 table, with
  entry 5 + 2k left invalid as a 1 GiB guard. The RAM identity map keeps
  its 2 MiB blocks; a stack's pages are RAM pages mapped a second time
  with the same attributes, through one level-2 table per stack and
  level-3 tables taken as needed, the pattern `cell/window.c` already
  uses to install 4 KiB pages at run time.
- **Growth is a stage-1 fault handled inside the cell.** Generated code
  bumps a stack's top and writes, with no check. The first touch of an
  unmapped page takes the synchronous exception from the current EL to
  `cell/vectors.S`, which today ends the cell on every exception. The new
  first step: when `ESR_EL1` says Data Abort from the current EL with a
  translation fault at level 2 or 3 and `FAR_EL1` is in a stack's usable
  GiB, take a page from the pool (and a level-3 table page if the level-2
  entry is invalid), write the descriptor, `dsb`, and `eret` so the
  instruction retries; the entry goes from invalid to valid, so no
  break-before-make. Anything else, a touch in a guard GiB included,
  takes the existing path: fault record, `PANIC`, `sv` prints it. The
  handler saves and restores only the registers it uses, on the native
  stack it was entered on, and `cell_fault_depth` still catches a fault
  inside the handler. No VM exit is involved: a stage-1 fault is resolved
  at EL1. The first touch of each RAM page in a cell's life is a separate
  stage-2 fault into KVM, once per page; `sv` can pre-populate the RAM
  memslot if the measurement says it should.
- **The pool.** Free RAM is the pages from the end of `.bss` up to 1 MiB
  below `SYS_STACK_TOP`, which makes the native stack's size a fixed
  constant rather than today's minimum; the ring and boot info sit above
  that. A fixed array of page numbers, filled once at start, hands pages
  out one at a time and takes them back on `trim`. One page per fault to
  begin with; the number is one constant.
- **Fixed limits.** At most 64 stacks per program, checked at compile
  time; 1 GiB per stack; one level-2 table page per stack, taken at
  start; at most 64 + 32 level-3 table pages, since 64 MiB of RAM is
  32 x 2 MiB. Running out of pool ends the cell with the stack's index and
  depth in the message. `trim` is an explicit call that unmaps every page
  above a stack's top and returns it (valid to invalid, so with TLB
  invalidation by VA). Nothing allocates after startup except these page
  maps, and they come from a fixed pool.
- **Measured before it is believed** (AGENTS.md 2.5): one page-in fault
  inside the cell; a first touch that also faults at stage 2, with and
  without pre-population; growing a `vec byte` to 1 MiB. All with
  `apps/hello`'s harness and recorded in `docs/measurements.md`. The
  exception path is this design's hot path, so the numbers decide the
  pages-per-fault constant.
- **Persistent roots.** `persist doc Doc;` declares a root whose growable
  parts live on a stack of its own, and that stack's region is a persistent
  object in the TTBR1 half (idea.md section 5). The sign bit still tells
  the two halves apart. Three rules that static roots make compile-time
  checks rather than the debug-build commit scan idea.md plans: a value
  stored into a persistent place may hold no `ref` rooted in the volatile
  half; links inside persistent data are `link`, so an object is
  self-contained bytes that replicate between devices as
  docs/concurrency.md wants ("addressed by id, not by location"); and no
  function values exist in data at all, which is the language's structure,
  not a rule. `commit doc;` is the explicit commit.
- **Messages are flat.** `send` takes a value with no `ref` or `view` at
  any depth (links inside it are fine, since the value is contiguous), and
  `decode T` verifies the bytes before they become a value: framing, every
  tag, every length, every link. A message type may contain `cap` fields;
  the compiler emits a descriptor per message type with their offsets,
  which is how `sv` moves capabilities and how the inspector reads
  payloads as typed records.
- **Hot reload is free.** State is the persistent stacks, code is the
  image, and no code pointer can exist in state. The compiler stores a
  hash of each persistent root's schema in the object; a new image whose
  hash differs must define `migrate` from the old type to the new, which
  the compiler demands by name.
- **One vCPU, no threads.** There is no thread model in the language: a
  worker is another cell, values cross through Channels as flat messages,
  and `spawn` is a `sys` op when a milestone adds it.

## 4) What the compiler proves and says

Everything is whole-program and deterministic. The checks: roots (no
reference outlives its root), bounds (every index checked, checks removed
where a linear fact proves them), flatness (messages and persistent
values), schema (message and root descriptors). `assert` is a fact and a
check, never an assumption: a model cannot add a fact without paying for
it at runtime, which is the one defense against models learning to satisfy
a checker instead of a program.

Diagnostics are one line each, machine-first:

```
E041 add:2 RootEscapes text -> doc.items
E012 area:1 NonExhaustive Shape missing Dot
```

code, definition and statement index, kind, details. A definition can be
checked alone (`check add`), since the store knows its dependencies.

## 5) The store and the projection

The source of truth is a graph, not files:

- A **definition** (`type`, `fn`, `global`, `persist`) is a node holding a
  syntax tree. Its identity is the hash of its canonical rendering with
  every name replaced by the hash it resolves to. Names are metadata, a
  table from name to hash, so renaming is a table edit and two definitions
  can share a name in different scopes without conflict.
- **Edges** are references between definitions, and later, from a scene
  node to the definition that produced it, which is provenance for free.
- The **projection** is the canonical rendering of section 2. It is the
  only form the model ever sees, so the tokens it predicts are as regular
  as the grammar.
- The model's operations are `show name`, `check name`, `put <text>` (a
  whole definition replaces its predecessor; there are no line edits) and
  `find` (by name, by type, by what it refers to). An edit is a new node;
  history is the old nodes.
- **Where it lives.** On the Mac, where apps are compiled today, SQLite is
  a fine prototype. On the OS the store is a persistent object with this
  schema, read by the same inspector that reads capabilities and the scene
  tree (idea.md, M5), so the desktop graph and the code graph are one
  graph. SQLite does not pass the third-party policy and is not needed.

## 6) Scope for a first version

In: the types of section 2; `rec`, `enum` and `packed`; `fn` with generic
parameters and trailing blocks; `if`, `for`, `loop`, `while`, `match`,
`return from`, `assert`, `panic`; globals; one `persist` root; the `sys`
surface generated from `cell/sys.h`; `bytes` and `decode`; `print`.

Out, until an app needs it: `stack T` (grow-shrink), slot and slice pools
as a library, strings beyond `arr byte` and `print`, read-only references,
threads, modules beyond one program, traits or interfaces (ADTs are the
only dispatch), operator overloading, closures (never).

The compiler is C11 on the Mac, emitting C11 against `cell/`, so it is
clang and lld to the end and nothing on the OS changes. A compiler in the
language itself, running in a toolchain cell, is a later bet, not a
first-version goal.

## 7) Open questions

- A guard page under the native stack needs the RAM identity map split
  into 4 KiB pages around the stack's bottom. It is independent of the
  data stacks and worth doing when that map is next touched.
- Persistent stacks (M2) use the same handler with a different pool, the
  object's pages in the window. Whether a `persist` root's region is the
  object's VA in the TTBR1 half directly, or a TTBR0 stack whose pages
  are the object's, is M2's call.
- How `persist` roots get their object and VA from `sv` at boot, and what
  `commit` costs with dirty logging, is M2's question (idea.md section 5).
- Whether the canonical rendering should put every statement on its own
  line after all, trading one token a line for the diff readability a
  reviewer wants. The store makes this a renderer flag, not a language
  decision.
