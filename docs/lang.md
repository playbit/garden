# The Garden app language

Status: built through lang_plan.md A7, and A8a of A8; the rest of A8, A9
and A10 are not. The language's working name is glang; the tool is
`lang/`, built to `_build/lang`, a source file ends in `.g`, and the
source is a tree, `src/`, in which a file is a namespace (section 2,
"Namespaces and files"), and every definition has a text hash and a code
hash (section 2, "The two hashes"). The front end, the renderer, the
checker, the memory model's checks, the C emission of everything
fixed-size and of the growable values on their data stacks, the
coroutines and channels inside a cell, with their single-owner handles
and the stacks each coroutine owns, the boot channel with the forms over
bytes, named constants and the zero defaults of a named construction,
channels, capabilities and `spawn` across cells, persistent roots of
fixed-size types, and named types, `prog` and constants of a record
(docs/source_plan.md L5) exist: `tests.hello`, `tests.tree`, `tests.memory`,
`tests.clicker`, `tests.framebuffer`, `tests.ping`, `tests.readonly`,
`tests.counter`, `tests.uncommitted` and `apps.compositor`, the
compositor, run beside their C twins, `tests.fetch` and
`tests.pingpong` are coroutines in one cell, `tests.actors` and `tests.ask`
with `tests.answer` are cells that talk, and `tests.settings` keeps roots
of a namespace under its own. docs/project.md section 7 makes it the app
language: new apps are written in it, and the C apps stay beside their
twins until it is stable. This file states the language; the
measurements and the reasons behind each choice are in
[docs/lang_research.md](lang_research.md), and the order in which it
gets built is in [docs/lang_plan.md](lang_plan.md).

## 1) Principles

- **Written by models, reviewed by people.** One way to write each thing.
  Whitespace carries no meaning but a line's end, which ends a statement
  where one can end. One canonical rendering, produced by the store, is
  the only form a model sees.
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

Every definition and every statement ends where its line ends, or in a
`;` ("Semicolons", below). Blocks are `{ ... }` and are expressions. The
parser accepts any other whitespace; the renderer emits one definition per
unit, on one line up to 100 columns, otherwise wrapped at statement
boundaries with two-space indentation, and writes no `;` but a record of
no fields' ("Semicolons"): a block of two statements or more, and a
`match` or a `select` of two arms or more, is wrapped however short it
is, a statement a line. That is the canonical form, which files and the
text hash are written in; `lang show` lays a definition out for a reader
at another width as well ("Reading", below).

### Semicolons

The grammar ends every definition, every statement, every arm of a
`match` and every case of a `select` with a `;`, and a text seldom writes
one: the end of a line is a `;` when the line's last token can end a
statement. The rule is Go's:

- **A line's end is a `;`** after a name, a number, a string, `true`,
  `false`, `break`, `continue`, `return`, `)`, `]` or `}`. Every
  statement and every definition ends in one of these. A comment at the
  end of the line changes nothing, and neither does the end of the text.
- **A line that ends in anything else goes on**: after an operator, a
  `,`, a `.`, `=`, `=>`, `->`, an opening bracket or any other keyword,
  the statement continues on the next line. So a record's fields follow
  `rec` on the lines after it, a `,` after each but the last, and a long
  expression is broken after an operator, never before one: a line that
  begins with an operator begins a statement.
- **A `;` may be left out before a `}`**, so that a list fits on a line:
  `{ a; b }`.

The four texts below are one function, and the first is its canonical
form:

```
fn countdown n int = {
  var left = n
  while left != 0 {
    print left "\n"
    left = left - 1
  }
}
```

```
fn countdown n int = {
  var left = n;
  while left != 0 { print left "\n"; left = left - 1
  }
}
```

```
fn countdown n int = {
  var left = n;
  while left != 0 { print left "\n"; left = left - 1; }
}
```

```
fn countdown n int = { var left = n; while left != 0 { print left "\n"; left = left - 1; } }
```

What follows from the rule:

- An `else` stands on the line of the `}` before it, `} else {`: at the
  start of a line it would follow that line's `;`. A call's arguments
  stand on the call's line, since an argument on the next line is a
  statement of its own; a construction goes over lines with a `,` after
  each field, the last too.
- **What is cut off is not always refused.** The rest of a statement on
  the next line is a statement of its own, and the compiler says so only
  when one of the two is wrong alone: a line that begins with `+`, `*`
  or another operator that is no sign is no expression (`E001`), a call
  left short of an argument is `E009`, a `return` left without its value
  in a function that has a result `E008`, and a `bool`, an `opt` or a
  handle left as a statement is `E013`. Where both halves stand alone
  the text checks clean and does less than it reads: `let y = a` and
  under it `- b` binds `a` and drops `-b`, since `-` is a sign too, as
  `return a` with `- b` under it returns `a`; under it `(b + 1)` is
  dropped the same way; `print "a"` with `"b\n"` under it prints `a`;
  and in a function of no result a `return` with `g a` under it returns
  before the call. The canonical
  form has no such line, so the texts at risk are the ones written by
  hand in the old habit; no check refuses a statement that is only a
  value yet.
- A record of no fields is the one definition whose last token ends no
  line: it is written `type Unit = rec;`, the only `;` the renderer
  writes in a file. A head ("Reading") is one line whatever it holds,
  so a block of two statements in one, a constant's value, has them
  parted by `; `.
- Where a `;` was wanted the parser says `expected the end of the line or
  ";"`, and what it got in its place is `the end of the line` when that
  is what stood there.

A statement a line is what a reviewer's diff wants: it shows the
statement that changed and no other. It is not cheaper: a `;` at a
line's end cost no token, a line costs one, and the source tree is 0.28%
more tokens in this form than in the one before
(docs/lang_research.md 1).

### Lexical

- Words: `[a-z][a-z0-9]*` for values, functions and primitive types;
  `[A-Z][a-z0-9A-Z_]*` for user types, variant constructors and constants,
  a constant by convention in capitals (`KIND_POINTER`), so that a protocol's
  names are spelled as the C header that defines them spells them.
- Keywords: `fn type rec enum global persist const let var ref copy if then
  else for in loop while break continue return from match assert panic try
  go await spawn select default raw asm at align section`. A keyword where a
  name could stand is reported as one (`expected a name, got the keyword
  "at"`), so that the reader knows the word is taken.
- `@` directly before a word begins a full name, `@scene.put`
  ("Namespaces and files", "A full name is the language's"), and stands
  nowhere else:
  `@ x` and `@1` are `E002 Lexical`.
- Literals: integers and decimals with no suffix, typed by context, so a
  float written `0` is fine; `"..."` is a `str` (section 3, "Slices");
  `true`, `false`.
- Comments: `-- ...` to end of line (so `a - -b` needs its space). There
  is no block form: every line of a comment says that it is one, in a diff
  or a search hit as in the whole unit, and no text needs escaping to be
  one.
  - A comment belongs to a definition: the one that follows it, the one it
    is written inside, or the one that ends on its line. In a text,
    comments after the last definition are the text's. In a file of the
    tree a comment outside every definition that an empty line or the
    file's end follows belongs to none: it is a free comment, the
    namespace's own at the top and a heading elsewhere, unless it stands
    directly under a comment beside a definition's end, which it then
    goes on ("Namespaces and files").
  - A definition has one comment, never several, and a free comment is
    one. The comment is one text, and in the store a field of what it
    belongs to or an entry of its namespace. The text is Markdown by
    convention, so that a long
    comment has paragraphs, headings and lists that a reader and a tool
    tell apart; the compiler does not read it. A line of it is what
    follows the `--` and the one space or tab that parts them, without
    the spaces and tabs at its end: indentation after that one is the
    text's, so a nested list and the lines of a code block keep their
    shape. The lines are joined by newlines in the order written; a bare
    `--` is an empty line, which is how a paragraph ends.
  - The renderer prints the text above the definition, each line as `-- `
    and the line, and a text's own after the last definition. So a comment
    written beside a statement moves above its definition, and a blank
    line between two comments of one definition is not part of the text:
    the paragraphs it parted are printed as one.
- Names: one word where possible. The standard library's are.

### Types

Type constructors are prefix words with fixed arity, so a type ends where
its last argument ends and needs no brackets:

```
int byte float bool            one token each: i64, u8, f64, one byte
i8 i16 i32 u16 u32 u64 f32     the narrow widths, where the width matters
Name                           a rec, an enum or a named type
arr 4 int                      4 elements, the count in the type: inline
arr byte                       sized at construction, then frozen, inline (length prefix)
buffer 64 byte                 up to 64 elements, the count in the type: grows and shrinks within it
buffer Item                    grow-only: the common array; references into it stay valid
view byte                      a view (data, len) into something rooted, read and written
slice Point                    a read-only array, 16 bytes: a borrow, or a field's own elements (section 3)
str                            slice byte: text, UTF-8 by convention, which nothing checks
ref Item                       a reference with a static root
link Node                      a relative reference: an offset inside the same array or pool
opt link Node                  nullable; opt applies to ref and link
packed Shape                   an enum stored at the size of each value's own variant
cap Channel                    a capability handle of a kind: Memory, Channel, Any, Display, Input
wchan Item  rchan Item         the write end and the read end of a channel of Item (section 4)
task int                       a running coroutine, its result awaited once (section 4)
cell                           a cell spawn started; its drop ends the cell (section 4)
prog Msg                       a program's hash, 32 bytes; Msg what it speaks on its boot endpoint
```

One word says whether a length changes, `buffer`, or is set once,
`arr`, and a count before the element type says that the size is the
type's, so that the value lies in a frame, a record or an element, where
one without a count lies on a data stack. A counted `arr` has no length
in front; a counted `buffer` is full at its count, and a `push` past it
ends the cell (`buffer full`). Both `buffer`s have `push`, `trim` and the
assignment of a whole value.

The count is a literal or a constant, and it stands first, so that a
type still ends where its last argument ends: after the element type it
would make `channel arr byte 1` read two ways, a channel of depth 1 or
one of `arr 1 byte`. A name after `arr` or `buffer` is the count or the
element type. In a type the grammar says which: nothing that follows a
whole type begins one, so a name with a type after it is the count,
`arr N Item`, and one without is the element type, `arr Item`. Where a
type is written as an expression, as the argument of a builtin that
takes one (`channel`, `decode` and the others of lang/sys.c) or as an
empty value, the arguments after the type are the builtin's own, a
channel's depth or the bytes, so the name is the count when it resolves
to a constant and the element type when it does not: `channel arr Item
DEPTH` is a channel of `arr Item` of depth `DEPTH`, and `channel arr N
Item DEPTH` one of `arr N Item`. In both places a lower-case name that
is no type word, with a type after it, is read as the count, since no
type is such a name, and refused as none: `arr n Item` with a local `n`
says that a count is a literal or a constant. A
type word is no reserved name: a local, a field or a namespace may be
called `buffer` or `arr` (`wgpu.buffer`, a field `buffer`). In a type,
and inside a type written as an expression, the word is the type's
whatever local has its name; as the head of a call a local hides it as
it hides any builtin, so where a local `buffer` is in scope `buffer
Item` is a call of the local, which is refused.

Storage rules: a value is laid out inline and contains no pointers; every
element of an `arr` or a `buffer` is fixed-size, so every element is at a
constant offset (a `buffer` of variable-size elements, iterated and not
indexed, waits for the first program that needs one); a `rec` or variant
holds its one variable-size field last, so every field is at a constant
offset too; a `packed` enum can be pointed into but not overwritten; a
`str` keeps a string of any length inside a record, which stays
fixed-size and indexable, its bytes behind it (section 3, "Slices"),
and a counted `buffer` keeps a small buffer edited in place.

A `prog T` is a program's code hash ("The two hashes"), laid out as an
`arr 32 byte`: flat, with a zero value, so it crosses cells and comes
out of bytes like any value (docs/source.md 11). `prog f` is the hash of
the program rooted at `f`, a function of the tree named by a lower name
or a full name, with no parameters (`E009`) and no type variables or
block parameters (`E011`); anything else after `prog` is `E008`. Its
type is `prog T`, `T` the type of the `endpoint T` calls in what `f`
reaches by reference, not through another `prog`, read before any body
is checked: `arr byte` when there is none, which is what a C binary is to
the checker; two types are `E008` and one that names a type variable
`E011`. Two `prog`s fit when their `T` is one type, so a `prog scene.Msg`
is no `prog arr byte`. A hash that arrived as data becomes one by
`decode prog T b`, `None` unless `b` is 32 bytes, or in a field of a
record that is decoded: nothing in the 32 bytes can be checked, and the
type is the sender's word. A function a `prog` names is a program of the
tree's check, as a `main` is ("The tree's check"). The emitter refuses
`prog f` in a program (`E036`) until spawn of a `prog` (lang_plan.md
A8g) and `start` (docs/source_plan.md G4): `f` is checked to be hashed,
so it is in the program, and all of a checked program is emitted.

### Definitions

A function is `fn name params -> type = expr`. A parameter is `name type`
and parameters are separated by commas: Go's parameter list without the
parentheses. A record's fields and a variant's fields are written the same
way. The result type follows `->` and is omitted when there is none; two
results are `-> int, int` and are bound with `let a, b = f`. The body is
always one expression after `=`. The renderer puts a record of
more than three fields one field per line. A field of a record or a
variant may be marked `deprecated` after its type, `age int deprecated`,
a word in that place and no reserved one: the field is read and never
written, which is how a stored type keeps a field it no longer uses
(section 3, "A type that changed").

```
type Item = rec id int, w float
type Todo = rec done bool, text buffer 64 byte
type Shape = enum Circle r float | Rect w float, h float | Dot
type Doc = rec items buffer Todo

fn mul a int, b int -> int = a * b
fn area s Shape -> float = match s {
  Circle r => 3.14 * r * r
  Rect w h => w * h
  Dot => 0
}
fn send ch cap Channel, msg view byte, gift opt cap Any  -- no arrow: no result
fn blank -> Todo = Todo { done = false }  -- the field not named, text, is empty
fn main = { exit 0 }

global count int = 0                   -- a global, on a stack of its own
const KIND_PRESENT u32 = 3             -- a constant: no storage, folded where it is used
const LIMIT int = 4 * 1024                 -- folded with checked arithmetic
persist boots int                      -- a persistent root, an entry of the instance's table (section 3)
```

A **named type** is `type Name = T`, `T` any type but the name of a
rec, an enum or another named type, which would be a second name for a
type that has one (`E008`); one that holds itself with no rec between
has no layout (`E025`). It is a type of its own: two types are one when
they have one full name, as two records are, so two named types of one
structure never fit each other. A value fits across the name at the top
and only there, Go's rule for a defined type: an `arr byte` fits where a
`Msg` is wanted and a `Msg` where an `arr byte` is, so `encode`'s bytes
go out on a `wchan Msg` and a `Msg` received is read by `load` and
`decode` as bytes are; but a `wchan Msg` is no `wchan arr byte`, a
`buffer Msg` no `buffer arr byte` and a `prog Msg` no `prog arr byte`. A named
number keeps its operators and takes a literal it can hold, `n + 1`, but
is no other number: `Count + int` is `E008`. A named type has no fields,
and a generic function given a `Msg` and an `arr byte` makes two
instances. To the code it is its structure: the emitted C and the code
hash are the structure's ("The two hashes"), so a program written with
`endpoint Msg` builds its twin's binary, written with `endpoint arr
byte`, byte for byte.

```
type Msg = arr byte                    -- arr byte under a name of its own
type Count = int
type Hello = rec kind u32, n Count

fn hello out wchan Msg, n Count -> bool = send out (encode Hello { 1, n + 1 })
fn kind m Msg -> u32 = load u32 m 0    -- a Msg is read as bytes are
```

A constant is `const NAME T = e`: `T` a scalar type (the integer types,
`byte`, the floats, `bool`, or a named type of one), `str` or a
record (below), and `e` an expression of
literals, other constants and the operators, which the compiler folds with
checked arithmetic, so an overflow, a division by zero or a shift by the
width or more in it is a compile error naming the constant; for `str`
the value is a string literal. A constant has no storage and no address:
it is a value wherever an expression of its type is, never a place, and
the emitted C carries the folded value as a literal. Where a literal is
required, the count of an `arr` or a `buffer` or a `channel`'s depth, a constant
stands too. Constants resolve in any order like every definition; a
constant defined through itself, directly or through other constants and
globals, is a cycle (`E017`).

A **constant of a record** is of a `rec` each of whose fields is a
scalar, a `buffer n byte` or a `prog T`; any other field is refused,
naming it (`E008`: `field xs is arr 2 int, which waits for a constant
that needs one`). Its value is a construction of the rec, named or
positional: a scalar field folded as a scalar constant is, a `buffer n
byte` field a string literal or a string constant of at most `n` bytes
(`E010` past it), a `prog T` field `prog f`, and a field left out zero.
No program reads one yet: the emitter refuses one in a program
(`E036`), and its reader is the app index (docs/source.md 11), which
holds it as `encode` lays out the rec, C's layout with natural alignment
on aarch64, a `prog` as its program's code hash. The front end computes
that layout (`lang/layout.c`), for a rec of at most 4,294,967,295 bytes,
and the C of every program that declares such a rec asserts its size,
its alignment and each field's offset with `_Static_assert`, so that the
C compiler checks it. The prelude's `App`
is such a record, `type App = rec name buffer 64 byte, about buffer 256
byte, main prog scene.Msg;`, 368 bytes, and an app is a constant of it,
`tests.clicker.APP`.

```
type Card = rec name buffer 16 byte, n int, main prog arr byte

fn quiet = exit 0

const NAME str = "quiet"
const QUIET Card = Card { name = NAME, n = 4 * 1024, main = prog quiet }
const BLANK Card = Card { }            -- an empty name, 0 and the zero prog
```

An untyped parameter is a generic one, monomorphized at each use. A
function value is passed as a trailing block and is a compile-time entity
that cannot escape; there are no closures and no function pointers. The
parameter that receives a block is declared with a parenthesized `fn` type:
`fn filter xs view T, keep (fn T -> bool) -> buffer T`.

### Namespaces and files

A definition lives in a namespace, a path of lower words written with
dots: `tests.clicker`, `scene`. Its **full name** is the namespace and its
name, `tests.clicker.main`. The text of a definition does not say which
namespace it is in; where it is stored says so.

- **A file is a namespace.** The tree's root is `src/`. The file
  `src/tests/clicker.g` holds every definition of the namespace
  `tests.clicker`, and a directory `src/tests/clicker/` would hold the
  namespaces under it, each a file of its own: a namespace has a file, a
  directory or both. The root namespace has no name for a file to
  carry: its definitions are in `src/prelude.g`, the one special case,
  and a namespace of the root named `prelude` is refused. A type's variant constructors are names of the type's
  namespace. A file that does not end in `.g` is not the language's;
  one that does and is not a namespace's name before it is refused.
- **A file's order is the author's.** A namespace is a list of
  entries, its definitions and its free comments, and its file has them
  in the order they were written. Functions that work together are
  written together, a table of constants beside the function that reads
  it. No order is imposed and none means anything to the compiler:
  definitions resolve in any order, a program is emitted in the order
  reached from its root ("A program", below), and the order is in no
  definition's hash ("The two hashes"), so moving a definition within
  its file rebuilds nothing. A new definition goes next to what it
  works with.
- **Free comments.** Between two definitions, before the first and
  after the last, comment lines one after another that an empty line or
  the file's end follows belong to no definition. Such a comment is an
  entry of the namespace where it stands, and by convention it is about
  the definitions after it, up to the next free comment: a heading.
  Comment lines that a definition follows on the next line are that
  definition's, as every comment before a definition is. A comment
  inside a definition and one beside its end, on its last line, are the
  definition's whatever follows them, and the comment lines directly
  under one beside its end go on with it when an empty line or the
  file's end follows them: one comment written over several lines. A comment is one run of lines: a
  paragraph inside it ends with an empty comment line, `--`, not an
  empty line.
- **A namespace's comment.** A namespace has a comment as a definition
  has, saying what it is for: an app's header is its namespace's. It
  is the free comment at the top of the file, before every definition
  and every other free comment. A namespace with none whose file
  begins with a heading says so with a lone `--` and an empty line, an
  empty comment, since the first free comment at the top is always the
  namespace's. The formatter removes an empty comment at the top that
  no free comment follows, where it tells nothing apart, and writes one
  it keeps as that one line.
- **A file's form.** `tools/format.sh` puts a file in its canonical
  form on every `make`, and changes no order. An empty line stands
  before and after a free comment. An empty line parts two definitions
  that follow one another unless both are of one kind, take a line each
  and have no comment: a table of constants stays together, and a
  definition with a comment, one of several lines, and a type beside a
  constant stand apart. An empty line means something in one place,
  directly after comment lines that stand outside every definition:
  it parts them from the definition after it, so that they are a free
  comment, or the end of the comment beside the definition's end above
  them. The
  formatter writes the others and reads none of them. So the file is a function
  of the namespace, its entries in their order, and the namespace of
  the file. A text alone keeps the order it was written in as well,
  with every comment the definition's after it and no empty line
  between its definitions.
- **A namespace and a definition may not share a name** in one
  namespace (`E028 Namespace`), since `scene.put` must not be both a
  field of a value named `scene` and a definition of a namespace named
  `scene`.
- **Resolution.** A name is looked for in the definition's own
  namespace, then in each enclosing one out to the root, then among the
  builtins. Otherwise it is written qualified, `scene.put`: the first
  word is looked for the same way, outward, and the first namespace
  that has a definition or a child namespace of that name decides; each
  word after it is a child of the one before; and the name is a
  definition of exactly the namespace reached. There are no imports. A
  local hides a definition of its name, as before, so `x.f` is a field
  when `x` is a local, and when `x` is a definition found before any
  namespace named `x`. A qualified name that names nothing is `E007
  Unresolved` with its namespace, `Unresolved scene.putt`, never a
  builtin. Two kinds of word are known by their text and are no names:
  the capability kind after `cap` (`cap Memory` beside a type `Memory`
  is still the kind), and a type word where a type is written as an
  expression, after `decode`, `channel`, `endpoint` or `load` and in
  the empty values `buffer T`, `buffer n T` and `arr n T`, where a
  definition of that name in sight hides the word and is refused as no
  type. `Some` and `None` are the opt constructors and `it` is a
  block's parameter: no definition may have their names. A constructor is a name like any other, in a construction
  and in an arm of a `match`: an arm on a value of another namespace's
  enum is written `lib.Two n => ...`, and one whose word names another
  enum's variant, or nothing, is refused with the name to write (`Two
  does not name lib.Two here`).
- **The prelude** is the definitions of the root namespace, `src/prelude.g`:
  the printers `print` expands to, and `App`, the record an app's
  constant is of (docs/source.md 11). They resolve from everywhere, so
  every program has them.
- **A program** is a function, named by its full name, and everything
  it reaches, in the order reached. `lang build src tests.hello.main`
  emits the program rooted at that function, and `lang check src
  tests.hello.main` checks it; no other definition of the tree is checked
  or emitted for it, and the root need not be called `main`. The tree
  itself has to be whole for any program to build: every file parses
  and no namespace has a name twice. A file that fails that, anywhere
  under `src/`, refuses every
  program, since what a name means depends on every definition between
  it and the root, and a definition that cannot be read may be the one
  meant. The order
  reached decides the order of the binary's globals, stacks and
  functions, and the emitted C and a failed check's line name a
  definition by its bare name, so a definition moved to another
  namespace and referred to by its new name builds the same binary, byte
  for byte. The compiler's own diagnostics and reports name a definition
  outside the root by its full name: `E008 tests.clicker.main:3`. A
  syntax error where a definition has no name yet has only its
  namespace to give, so in a file of the tree it ends with its place:
  `E001 tests.clicker.?:0 Unexpected expected a definition, got "}",
  line 41 of src/tests/clicker.g`.
- **The tree's check.** `lang check src`, with no program, checks the
  tree as a commit of it is held to (docs/source.md 6), in three steps,
  each run when the one before is clean. Every definition resolves and
  is checked, whether or not a program reaches it, in one pass, so that
  a type error is said once; and the tree's apps (docs/source.md 11),
  the constants of the root namespace's `App` when it is a `rec`, are
  held to what the app index holds, each refusal `E004` at the
  constant: more than 4,096 apps, said at the 4,097th; more than 4 MiB
  of their entries, said at the one that passes it; and an entry of
  more than a value of the store, 1 MiB, counted as the entry's 40
  bytes, the record's size in its layout ("Definitions") and the full
  name, `E004 x.APP:0 Limit its app entry is 2000157 bytes, past the
  1048576 a value of the store holds`. So what the check passes a ref
  can advance to, and a merged tree past a limit is a merge session, in
  which apps can be deleted. Then every function named `main`, and
  every function a `prog` names ("Types"), is a program, held to what
  `lang build` of it would refuse, the stacks pass, the coroutine pass
  and the emitter's refusals, with no C written, and counted once
  however many `prog`s name it: a tree that checks holds no `main` and
  no program a `prog` names that does not build, whatever the function
  is called, and a function named `main` that is no program's root is
  refused. Then
  every definition no root has reached so far is a root of its own for
  the stacks pass and the coroutine pass, since a root that escapes or
  a handle moved twice is as wrong in a function nothing calls yet; a
  declaration without a body is fine until a program reaches it. The
  second and third steps end at the first root that fails: a function
  two programs reach would say its error twice. A function with type
  variables or block parameters is checked where it is used ("The two
  hashes": only an instance has code), so one that nothing in the tree
  uses is held to its syntax and its qualified names alone; no program
  holds it. Clean, the check prints no report and one line, the
  definitions without the variants and the programs counted, as `124
  definitions, 16 programs`; `make` runs it on `src/` in every build.
- **Two renderings.** The **short form** is what a person and a model
  read and what a file holds: every reference in the shortest form that
  resolves to its definition from where it stands, the locals in scope
  taken into account. `lang fmt src` lists the files that are not in
  their canonical form, every reference short and the empty lines where
  "A file's form" puts them; `lang fmt src src/tests/hello.g`, a file named as that list
  names it, prints the file's, which is how `tools/format.sh` rewrites
  one; and `lang fmt src tests.hello.main` prints one definition's short
  form. The **full form**, `lang
  full src tests.hello.main`, writes every reference to a definition, a
  type, a constant and a variant constructor among them, as `@` and its
  full name from the root, `@scene.put`, a root definition's
  being `@printint`, and is what the source graph stores and the text
  hash is over ("The two hashes"), so that what a stored definition
  means does not depend on what else exists. A local, a field, a
  builtin, a type variable, the word after `cap`, an operand of `asm`
  and the definition's own name are written bare in both. An operand
  of `asm` is one lower word, a local or whatever the rule finds, so
  the full form does not fix one that is a global: a nearer global of
  its name takes it, with no change to the text. Nothing is built with
  `asm` yet (`E031`), and the step that builds it (lang_plan.md A9)
  has that to settle. So the `@` tells a definition from
  a field of a local that has its namespace's name, `@scene.put scene`
  beside `scene.n`, and a root definition from a builtin or a type
  variable of its name, `@write` beside `write`.
- **A full name is the language's.** `@scene.put`, where a
  reference to a definition may stand, names the definition of that
  full name from anywhere. Its words are namespaces from the root until
  one is a definition of the namespace reached, and what follows that
  one is fields of its value, `@lib.count.n`. No local hides it and
  nothing nearer takes its place: `@helper` under `let helper` is the
  root's function, and `@write` is the root's `write` and never the
  builtin, where a bare `write` is whichever the rule finds. One that
  names nothing is `E007 Unresolved @lib.gone`, and it is written as
  it stands in every form; `cap @Memory` is one, since a kind is no
  definition. Where a name is defined or bound, before a field's name
  or a keyword, an `@` is `E001`, and so it is in a type before a lower
  word that no `.` follows, `@int` or `@buffer`: a type's full name ends
  in an upper word. In an expression `@int` is the root's definition
  named `int`, or `E007` without one.
  - So a text may mix the two forms, and a tree with every file in its
    full form, which `lang full src src/tests/hello.g` prints for one
    file, is the same tree: its full form is itself and its short form
    is the files'. The tests hold `src/` and every test tree to that.
  - The short form writes a full name in one case: where nothing
    shorter reads back as the definition. That is a root definition
    under a local or a nearer definition of its name, and a namespace
    whose first word something nearer has. Everywhere else the
    formatter shortens a full name, so a person may write one and never
    has to.
- **Reading.** Three commands read the tree by name, so that a reader
  opens no file to learn what a namespace holds, what a definition needs
  or who uses it. They print listings, which read like the source and
  are not it: a **head** is a definition on one line without a
  function's body and a global's value, a type and a constant
  whole, a record's fields on the one line. Where a head stands outside
  its file, in `show` and `find`, its own name is written in full,
  `lib.widen`, and every other name in it as its file has it, short from
  the head's namespace: the `Shape` of `fn lib.widen s Shape` is
  `lib.Shape`.
  - `lang list src tests.clicker` prints a namespace: its entries in
    their order, a definition as its head and, after `--`, the first
    sentence of its comment, and a free comment, the namespace's own at
    the top and each heading, as its lines; then the namespaces under
    it, each `namespace`, its full name and the first sentence of its
    comment. `lang list src` prints the root's. The empty comment at a
    file's top, which marks that the namespace has no comment ("A
    file's form"), is left out, so a listing that begins with a comment
    does not say whether it is the namespace's or a heading; the line of
    the namespace in the listing above it does.
  - `lang show src tests.clicker.rect` prints the definition as its file
    has it, with its comment, and after it every definition it refers
    to, in the order first referred to: its comment and its head, its
    full name standing where its name does. That is what a change to
    the definition has to know. A width after the name, `lang show src
    tests.clicker.rect 60`, 20 to 400 columns, lays all of it out for a
    page that wide, where the file's form is laid out for 100: what
    passes the width breaks where a line may go on ("Semicolons"), a
    record's fields, an enum's variants and a construction's fields a
    line each, a function's parameters, and a variant's fields when its
    own line still passes, a line each after the first, two deeper than
    the function or the enum, and an expression after an operator, `=`,
    `then`, `else` or `=>`, the loosest first, one deeper; the `else
    if`s of a chain that breaks stand in a column, one deeper than its
    first `if`. A call's arguments stand side by side, and a line that
    ended after one would end the statement, so a call breaks only
    inside an argument, a construction's fields or an operator in
    parentheses, counting the arguments after it on the line; a call of
    names and numbers alone, a comment, a long string and a long name
    do not break, and what follows an `else` on a branch's line may
    pass the width by its first words. What it prints
    is not the file's form, but reads back as the same definition, the
    same text hash.
  - `lang find src put` prints every definition whose full name is the
    name given or ends with it at a word, `scene.put` and any
    other namespace's `put`, each as its head with its full name, a
    variant constructor as `variant lib.Circle of lib.Shape`; and under
    each, indented, the places that refer to it, a definition and a
    statement as a diagnostic names them (section 5):

    ```text
    fn scene.put ring view byte, n Node, text str
      apps.home.background:1
      apps.home.line:1
      tests.clicker.main:11
      tests.clicker.rect:1
      tests.clicker.line:4
    ```

    The references are the resolver's, so a name in a comment, a local
    of the name and another namespace's definition of it are none; a
    reference to a variant constructor is one to its enum as well.
- **A text is still a list of definitions.** `lang check file.g` takes
  any number of them as definitions of the root namespace, beside the
  prelude and with no other namespace in sight, and checks each as a
  root; `lang check file.g name` checks one and what it reaches, `lang
  build file.g` emits the program rooted at its `main`, and `lang fmt
  file.g` renders it with its names and its order as written. The
  compiler's tests and this document's examples are texts.
- **Limits:** a name of 64 bytes, namespaces 8 deep and 4,096
  definitions and free comments in a file (`E004 Limit`). The compiler reads the whole
  tree on every run and holds it as one unit: 1 MiB of text for now.

### The two hashes

Every definition has two hashes, both SHA-256 (docs/source.md 3).
`lang hash src tests.hello.main` prints them on one line with the name,
the text hash first; `lang hash file.g name` does it for a definition
of a text. The definition and what it reaches are checked first, and a
failed check prints its diagnostics and no hash. The stacks and
coroutine passes are not run: a hash does not say that a program
builds. `lang/hash.c` holds the format, a byte for every kind of thing
hashed.

- **The text hash** is over the byte 1 and the full form, the comment
  included: `{ printf '\001'; lang full src name; } | shasum -a 256`
  gives it. It changes when someone edits the definition or its
  comment, or renames or moves something it refers to. It needs nothing
  checked.
- **The code hash** is over what the emitted code depends on, with the
  names gone. It is computed after the checker, over what the checker
  found:
  - A local, a parameter, a block's parameter and `it` are the position
    of their binding among the bindings in scope where they are used,
    and the place that binds one holds no name.
  - A field is its position in the type the checker gave its value, in
    `x.f` and in a named construction; a variant is its position in its
    enum; a type variable is its index among its function's.
  - A reference to a type, a constant, a global or a persistent root is
    the code hash of what is referred to. A call, a `go` and a `spawn`
    of a function refer to the **instance** the checker made for them:
    the function with the types bound to its variables, which is what
    the compiler checks and emits. A `print` refers to the prelude's
    printers.
  - A named type is its structure. After a clean check every type is
    made its structure (`check_structural`), so the hasher and the
    emitter see no name and `endpoint Msg` is hashed as `endpoint arr
    byte` is. A named type's own code hash is its structure's as a node
    alone, SHA-256 of the byte 0x10 and the type's bytes.
  - A `prog T` is its type byte alone, since no code depends on `T`.
    `prog f` is its expression byte and a reference to `f`'s instance,
    so the code hash of whatever holds a `prog` changes with anything
    `f`'s program reaches, and its text hash does not; a `prog f` in
    `f`'s own reach is a cycle, hashed as a unit (below).
  - A constant is its type and its folded value, so `const K int = 4 *
    1024;` and `const J int = 4096;` have one code hash, and a count
    named by a constant is hashed as its value. A constant of a record
    is its rec and each field's folded value in field order, a `prog`'s
    as a reference to the program's instance: its code hash changes
    with a field, with the rec's structure and with anything the program
    reaches, and not with how the value is written, where the constant
    is or what its rec and fields are called.
  - A function's own bare name is in its code hash, since a failed
    check prints it, and so is the statement a check is in, by the
    body's shape. A global's and a persistent root's full name is in
    theirs: two globals of one type and one initializer are two pieces
    of state, and `a.count` and `b.count` share a bare name.
  - Every other word is the language's, a builtin, a type word, an
    operator, and is hashed as its bytes; an integer literal is its
    value, a decimal and a string literal are as written. A comment is
    not in it.
- **A function with type variables or block parameters is a template**
  and has no code hash of its own: `lang hash` prints `-` for it. A
  field of an untyped parameter is found by its name in each instance's
  type, so `fn first x -> int = x.id` reads another position for
  another record, and only an instance has code to hash. A function
  without them has one instance, whose hash is the function's.
- **A persistent root's schema hash** is SHA-256 of its schema, the
  shape of its type with the names of its fields and variants and no
  type's own name (`lang/shape.c`; docs/store.md, "A persistent root's
  schema"), kept in every entry of the root and in the binary (section 3,
  "A type that changed"). A persistent root's own code hash is its full
  name, its type and its schema hash: the code hash has no field's name,
  and the binary holds them, which a start compares with an entry's, so
  that `rec x int, y int` and `rec y int, x int` are one type to the
  code and two schemas to a root.
- **So** renaming a type, a field, a variant, a constant, a parameter
  or a local changes text hashes and no code hash, and so does moving a
  function, a type or a constant to another namespace, but for a
  function a `spawn` with no name given starts: the last word of its
  namespace may name the spawned cell and so its table (section 4,
  "Actors"), and the spawn's code hash holds it (`lang/hash.c`,
  `put_spawn_word`), whether the spawn names its cell or not. Two types of one
  structure have one code hash: `rec id int, w float` whatever the
  record and its fields are called. Renaming a function changes its
  code hash and those of what reaches it; so does renaming or moving a
  global. A definition moved within its file, and a free comment
  written, changed or removed, change no hash of any definition: the
  order and the free comments are the namespace's.
- **A local that hides a definition does not reach it.** `let count =
  2;` beside a `global count` in sight is the local alone: the global
  is not the program's and its initializer does not run. Otherwise the
  name of a local would change what a program does.
- **Cycles.** Types reach each other through `link`, and a global and a
  function that reads it reach each other when the global's initializer
  calls the function. Definitions that reach each other are hashed as
  one **unit**. Each member is hashed with the references into the unit
  as a placeholder, then as many times as the unit has members with
  each such reference as the hash that member had the round before, so
  that two members end with one hash exactly when nothing tells them
  apart. The distinct hashes, in the order of their bytes, are the
  unit's classes; the unit's hash is over each class's member with the
  references into the unit as the numbers of their classes; and a
  member's code hash is over the unit's hash and its class's number. So
  `type A = rec n opt link B; type B = rec n opt link A` and `type N =
  rec n opt link N;` are one structure with one code hash, and where
  `A` and `B` are two structures, `rec x opt link A, y opt link B` is
  told from `rec x opt link B, y opt link A`. A cycle of more than 256
  definitions is refused.
- **A program's hash** is the code hash of its root function, for a
  program named by its root: `lang build src tests.hello.main`. `lang
  build file.g` is not one: every definition of the text is a root
  there, so each is checked and a global `main` never names is in the
  binary with its initializer, and `lang hash file.g main` is the hash
  of what `main` reaches and not of that build. Two
  programs with one hash behave the same, and their binaries are the
  same bytes unless the program holds two definitions of one code hash,
  two types of one structure given to one generic function or two
  functions of one name and one body in two namespaces: the compiler
  still emits a copy for each, where a program that uses one of them
  twice has one copy; and for a program with persistent roots, whose
  binary holds each root's place in the tree, its file's path from the
  tree's root and its line, and its type's name, which a development
  start's warning names and no hash covers (section 3, "A type that
  changed"): a comment that moves a root's line, or a type renamed,
  changes the binary and not the hash. Different hashes promise nothing: a function
  renamed where no check can fail builds the same binary under another
  hash. The hash does not cover the toolchain (docs/source.md 10).

### The source graph

The tree can be held in a graph as well as in a directory
(docs/source.md 4, which is the design; the bytes are docs/store.md's,
"The source graph"): definitions, namespaces and commits as objects
named by their content, in root 0 of a key-value store that is a tree
(docs/kvt.md), refs beside them, and sessions, uncommitted work, and
the app index in root 1. A Garden's graph is held by its source cell,
`apps/source.c`, the graph and the compiler on the cell's default
store, which `garden src` speaks to with the words of `lang graph`
below (docs/source.md 6), and which meets another Garden's refs when
the replicator brings them (`graph_meet`, docs/source.md 5). That
graph is canonical; on the Mac `make` builds from `src/`, its export,
and `lang graph` is a tool and the test of the mirror between the two.
lang's library says what it says through two sinks its embedder gives
(`lang/out.h`), an operation's answer and what is wrong: `lang` binds
them to its standard output and standard error, and the source cell
to records on its Channel.

- **`lang graph <store> <operation> [arguments]`.** The store is a file
  holding a key-value store's bytes, made when it does not exist with a
  random hash key and replica id, since it syncs with nothing. A
  command locks `<store>.lock` for its length, so that several agents'
  commands take turns, reads the file whole, and writes it back through
  a rename when the operation succeeded and changed it, so that a
  command that fails leaves the file as it was; once the file has four blocks
  of 2 MiB, a command that made it take a block compacts it first.
- **Every operation reads its tree whole.** The namespaces and
  definitions of the tree it names become files in memory, each stored
  definition in its full form, and the compiler reads them as it reads
  `src/`, numbering them as it numbers the export's, so that `list`,
  `show`, `find`, `check` and `hash` print what the same commands print
  of the exported directory. A tree's full forms are its text, which is
  why it meets the unit's megabyte before its files do (docs/source.md
  12).
- **Every write is that tree edited and read again.** A text a write
  brings is parsed alone first and can be written in the short form, as
  a file is; then it is put into the tree's files, the tree is parsed
  and resolved, and every definition is rendered in its full form and
  hashed: the objects that are new are written, with the namespaces
  above them, and the session's entry. A write refuses a text that does
  not parse and a tree whose names are not a table, a name twice in a
  namespace, a namespace and a definition of one name or a limit
  passed, and changes nothing then. Every other error, a reference to
  nothing, a type that does not fit, is the session's to have and a
  commit's to refuse. A write prints the session's new root.
- **Where an operation reads**, `<where>` below, is a session's name, a
  ref's name, which is its head, or 64 hexadecimal digits of a commit.
  A name of a session is 1 to 64 bytes of `a` to `z`, `0` to `9` and
  `-`, and of a ref 1 to 58, so that `merge-` and it name a session;
  neither is 64 such digits. A namespace is named by its full
  name, the root by `""`; a definition by its full name, but after
  `after`, which names an entry of the same namespace by its own name.
- **The operations.** Sessions, writes and history:

  | operation | what it does |
  |---|---|
  | `open <ref> <session>` | a session on the ref's head, or on an empty tree when the ref has no commit; refused when either name is a session's or a ref's, or 16 sessions are open. Prints its root |
  | `sessions` | each session's name, ref and base, `none` for none, and a merge session's other commit after them |
  | `abort <session>` | the session dropped with its conflicts; what it wrote stays |
  | `put <session> <namespace> [after <name>] < text` | the text's definitions and free comments into the namespace, made when it is not there: a definition that exists is replaced where it stands, and what is new goes after the entry named, or at the end, together, in the text's order; the free comment at the text's top is a heading too |
  | `replace <session> <namespace> < text` | the namespace's comment, entries and order become the text's, as a file's: what it does not define is deleted |
  | `delete <session> <name>` | the definition removed, or the namespace, when it holds no entry and no namespace; in a merge session, a conflicted definition, or a namespace whose comment conflicted, that it no longer holds kept so, a namespace's delete clearing the conflicts of its comment and of the definitions in it |
  | `move <session> <name> <name>` | the definition renamed, every reference to it rendered with the new full name, a type's constructors with it; into another namespace it goes at that namespace's end |
  | `place <session> <name> [after <name>]` | the definition moved within its namespace: after another, or to the top |
  | `import <session> <directory>` | the session's tree becomes the directory's, read as `src/` is; when the directory's `.base` is another commit than the session's base, an unedited session moves to that commit first, so that its commit is the merge, and an edited one is refused |
  | `commit <session> <message> [author]` | a commit of the session's tree onto its base, and the ref moved to it; refused when the tree does not check (the tree's check, above), while the session holds conflicts, and when its root is its base's unless it is a merge session, whose commit has both parents. When the ref no longer holds the session's base, the commit is written beside it and merged into the ref as `merge` does, ours the session's: the automatic commit, or this session the merge session, status 3. Prints the commit's hash, or the merge session's root and its conflicts; the session stays open on it |
  | `merge <ref> <where> [session]` | the commit at `<where>`, a ref or a commit (a session's work has no commit), merged into the ref, whose name is no session's (docs/source.md 5): nothing to do; a fast-forward once its tree checks, which is how a ref with no commit is branched from another; the automatic commit of a clean merge that checks, both heads its parents, a zero clock, no author and no message, the ref moved to it; or, when it has conflicts or does not check, the merge session named, its base the ref's head and its conflicts holding the head's side, status 3, and without a name a refusal that prints the conflicts. A merged tree that does not parse or whose names are not a table is refused with nothing changed, and so is one whose check fails with status 2, a fault, which a merge session could not resolve; one whose apps pass the app index's limits does not check, and is a merge session. Prints the commit, or the session's root and its conflicts |
  | `conflicts <session>` | a merge session's conflicts, a line each in the order of their names: `both`, `deleted` (one side changed it, the other deleted it) or `rebound` (the merged tree reads a bare name in it otherwise), `comment` for a namespace's comment, the full name, and the base's, ours and theirs text hashes, `none` for none. A write that names a conflict clears it: a `put` or a `delete` of the name, a `move` from it, a `replace` or a `delete` of its namespace, which names the namespace's comment and its definitions and not the namespaces under it, an `import` |
  | `log <where>` | the commits from it back, the first parent each, which for a commit of two is the one of the lower hash, so that a ref's log past a merge may go down the side merged in: the hash, the time of its clock in UTC, `merge` for an automatic merge's, its author and its message's first line |
  | `diff <where> <where>` | the names that differ, `- name`, `+ name` and `~ name` for a definition gone, new and changed, and `~ namespace name` for a namespace whose comment, headings or order changed with no definition |
  | `apps <ref>` | the apps at the ref's head (docs/source.md 11), a line each in the order of their full names: the constant's full name, its program's hash, the record's `name`, `--` and its `about`, `tests.clicker.APP <64 digits> Clicker -- Twelve rects that turn on and off at a click`, and for an entry of another `App` than the one `lang` decodes, its full name, `-`, `schema` and the schema. Read from the ref's app index, which every advance of the ref, a commit, a fast-forward and an automatic merge commit, writes from the apps the tree's check folded, right after the transaction that moved the ref, a failed write failing the operation; an index whose header is missing, names another commit than the head or counts other than its range is written again from a scan of the head first |

  and the reading of a tree: `show <where> <name> [columns]`, `list <where>
  [namespace]`, `find <where> <name>`, `check <where>` and `hash <where>
  <name>`, which print what `lang show`, `list`, `find`, `check` and
  `hash` print of a directory, but that `list` begins each definition's
  line with its text hash; and `export <where> <directory>`. `lang apps
  <directory>` is the scan of a directory, step 1 of the tree's check
  and the fold, and prints what `apps` prints; it writes nothing.
- **The mirror** (docs/source.md 7). `export` writes the tree as `src/`
  is, each namespace's file in its short form, and only the files whose
  bytes changed; removes every `.g` file and every directory left empty
  that the tree has no namespace for, leaving other files and names that
  begin with `.` where they are; and writes `<directory>/.base`, the
  commit the tree is, a session's base, 64 hexadecimal digits and a line
  feed, zeros for a session on nothing. A namespace that has namespaces
  under it and holds nothing is a directory and no file, as `src/tests/`
  is; every other namespace has its file, an empty one when it holds
  nothing; a directory that holds no namespace's file is no namespace.
  So `src/` round-trips: `make` imports it into an empty graph and
  commits it, exports the commit, compares every `.g` file and the two
  lists of them with `src/`, and imports the export into a second empty
  graph for the same root (`lang/roundtrip.sh`, acceptance 1 of
  docs/source.md 12). The mirror's import of docs/source.md 7, a session
  on the base and a commit of it, is `open`, `import` and `commit`.

### Expressions and statements

```
let x = e               binding, not written through its name (section "Binding and references")
var x = e               mutable binding
x = e   x.f = e         assignment through a place or a reference
f a b   f (g a) b       application by juxtaposition, tighter than operators
f a, b                  refused where nothing takes two values (E013): the comma ends the call
clock ()                a zero-argument call; a bare name is never a call
xs[i]  s.w  0..n  xs[i..n]   index, field, range, and a range of xs: a view, or of a slice a slice
Item { 1, 0 }           construction, positional: every field; Item { id = 1, w = 0 } named
Item { id = 1 }         named: a field not named is its type's zero value (section 3); Item { } names none
Circle { 1 }  Dot       variants;  Some e  None  for opt
if c then e1 else e2    branches are expressions and a block is one; else is optional
if let x = e then e1 else e2    e is opt T; x is T in e1
try e                   e is opt T or bool: its value, or panic on None or false
go f a b   await t      start a coroutine, a task T; wait for it: opt T, or bool for a task of no value (section 4)
spawn f a b             start a cell of this binary at f, the arguments its first message: an opt cell (section 4)
spawn f "fred" a b      the same, the cell named by the spawner's name and ".fred" (section 4)
send tx v   recv rx     bool, and opt T; clone tx   drop tx   for v in rx { }   select { ... } (section 4)
for x in xs { }   for i in 0..n { }   loop { break }   while c { }
match e { Pat a b => e; ... }
return e   return e from outer       the latter returns from an enclosing call, checked statically
assert c                a fact the compiler may use and a check the program keeps
panic "message"         ends the cell with a message, through SYS_OP_PANIC
filter xs { it > 0 }    a trailing block is a function value; params: { a b => a + b }
print "n = " n "\n"     print is the one variadic builtin, statement only: evaluates its arguments, then one WRITE
trunc x                 the integer part of a float, toward zero
int e  u32 e  float e   a number as another type, by the type's name; out of range ends the cell
```

Operators and precedence are C's minus the bit-twiddling surprises,
tightest first: `* / %`, `+ -`, `<< >>`, `&`, `^`, `|`, the range `..`,
`== != < <= > >=`, `&&`, `||`, with `!` and unary `-` tighter than all.
Integer arithmetic is checked in debug builds; wrapping is explicit.

- **The bit operators** `&`, `|`, `^`, `<<` and `>>` stand where C has
  them but for one place: above the comparisons, so that `f & CLIP !=
  0` is `(f & CLIP) != 0`, where C reads `f & (CLIP != 0)`. Against `+`
  and `-` and among themselves they are C's, so `a + b << 2` is `(a + b)
  << 2` and `a | b & m` is `a | (b & m)`. So the one place a C reader
  can be misled is a bit operator beside a comparison, and it reads the
  way the line means: C's reading, `f & (CLIP != 0)`, would be a type
  error here, since the bit operators take no `bool`.
- They take the unsigned integer types alone, `byte`, `u16`, `u32` and
  `u64`, both operands of one type as every binary operator's operands
  are, a shift's count too: `x >> 8`'s literal is `x`'s type, and `x >>
  n` with an `int` count is written `x >> u32 n`. A signed value is
  `E008` (`& on int: the bit operators take byte, u16, u32 and u64`),
  and converted first, `u64 x`, which ends the cell when `x` is
  negative; so `>>` is always logical and no shift reaches a sign bit.
- `<<` drops the bits it moves past the width, as a bit operation does:
  it is no multiplication, which `*` is, checked. A shift by the width
  or more ends the cell where it is, `shift by the width or more`, as a
  zero divisor does. A constant folds them the same way, where such a
  count is `E010` (`shift by 32, the width of u32 or more`).
- There is no `~`: `x ^ M`, with `M` the type's every bit, flips them,
  and `x & (M ^ f)` clears the bits of `f`.

### The order of evaluation

The parts of a form are evaluated left to right, each before the next
begins, and each part's value is the one it had when it was evaluated:
the operands of an operator, the arguments of a call and of `print`, the
fields of a construction, a function's results, the channel and the
value of a `send`. A construction's field that holds slices, or is
variable-size, is built where it lies once the others are evaluated.
So `xs[0].w + f ()` reads `xs[0].w`, checked against
the length `xs` has then, before `f` runs, whatever `f` does to `xs`. A
reference, a view or a variable-size value is taken as its place, which
a later part may change; what it may not is section "Binding and
references".

Five forms are the exception. Each takes a place, an element whose index
is checked, the end of a buffer or a view of bytes, and evaluates it
last, after the parts that may change it, so that the check and the use
are one step that nothing runs between:

- **An index** evaluates its index before what it indexes:
  `xs[0..2][f ()]` calls `f` and then takes the slice of `xs` as `f`
  left it.
- **An assignment** evaluates its right side before its place:
  `xs[i].w = f ()` calls `f`, then checks `i` against the length `xs` has
  and writes. A variable-size value is built where its place is, after
  the place: a binding, a field of one, or an element holding slices
  (section 3, "Slices"), whose value may not shrink the buffer it is
  built in (`E022`), nor, when that buffer may be one of several,
  `(if c then ref xs else ref ys)[0]`, any binding as long-lived. The
  place's old handles are dropped before the value is built, but after
  the values of a construction of the place's type are evaluated, so
  one may take a handle of the old value along,
  `h = HC { "delta", h.c }`; any other value, a construction wrapped in
  an `opt` or made `packed` too, and a construction's variable-size
  field, are built after the drop and may not use the place at all
  (`E027`, `h used in the value its assignment builds after dropping its
  old handles`). A place reached from a global is the exception, since a
  function the value calls may use the global and no rule sees that
  through the call: its value is built aside, on a temporary, then the
  place is evaluated, its old handles dropped and the value copied in,
  with nothing run between the drop and the copy. So `g = f ()`,
  `g.h = f ()` and `gs[i] = f ()` may use the old handles in `f`, and
  `i` is checked after `f` ran, as for a value of fixed size; the cost
  is a copy of the value (`lang/test/build_global_handles.g`). A
  construction in such a value takes no link into the place's root,
  since a link is an offset from its own field and the copy moves it
  (`E023`, `a link into gs in the value built aside for gs[], which its
  copy would break`): the link field is assigned after, `gs[0].next =
  Some (ref gs[1])`. A whole value's links point into itself and move
  with it.
- **`push xs v`** builds `v` before it evaluates `xs`, takes the new
  element's slot and checks a counted buffer's room, so a `v` that trims
  `xs` or pushes onto it runs first. An element holding slices is built
  where it goes, after the slot: its value may not shrink `xs` (`E022`),
  nor, when `xs` may be one of several buffers, any binding as
  long-lived, and one that pushes onto `xs` ends the cell where the
  element is stored (`buffer grown while its element was built`).
- **`for x in xs`** over a buffer, an `arr` or a slice runs once for
  each element `xs` has when the loop begins, reads each element when
  it reaches it, and ends at the first one `xs` no longer has: a `trim
  xs` in the body, or a smaller whole new value, by a call too, ends
  the loop, and an element pushed in the body is not visited. A view's
  length is its own, and so is an `arr n T`'s: the loop runs once for
  each of its elements. A view, a slice, an `arr n T` and a `buffer n T`
  in a buffer's element or behind a reference are read where they lie,
  so what they lie in may not shrink in the body (`E022`, `xs under a
  reference into it held elsewhere`), nor, when that is a global, may
  the body reach a suspension point.
- **`load`, `store` and `sendraw`** evaluate their bytes last, after
  the offset, the value and the gift: `load u32 bs[0..4] (f bs)` calls
  `f` and then takes the view of `bs` as `f` left it, so a view past
  the length `bs` has then ends the cell (`slice out of bounds`). The
  gift has moved by then, so `sendraw c (try map m) (Some m)` is refused
  (`E027`); `let v = try map m` before it maps the object first.

### Binding and references

- `let x = e` and `var x = e` copy the value of `e`, unless `e` has a
  reference type (`ref T`, `view T`, `slice T`, `opt ref T`), in which
  case `x` aliases what `e` refers to. A reference comes from `ref
  place`, from a call that returns one (`push` returns `ref T` to the new
  element, and a buffer of slices the new slice borrowed), from a
  parameter or variable of reference type, from reading a `link` field
  or a slice field, from a range `xs[a..b]`, or from a literal.
- References are transparent: `r.f`, `r[i]` and `r.f = v` reach through.
  `copy r` is the referenced value as a value, which is the only way to
  copy a whole value out through a reference.
- Assigning to a `var` of reference type retargets it when the right side
  is a reference and writes through it when the right side is a value. A
  `let` reference is never retargeted. A retarget stays within the
  reference's root, as a cursor moves over a pool, `cur = ref pool[k]`,
  and never to another binding (`E021`), so a write through the
  reference, anywhere in a loop, is a write into that root.
- A `let` and a parameter are not written through their own name: an
  assignment to one, to a field or an element of it, and `ref` of it are
  refused (`E014 Immutable`), as are passing it to a `ref T` parameter
  and a take out of it (section 4). A view of one is not held to that: a
  slice of it, or the value passed to a `view T` parameter, is written
  through element by element, and a take through the view empties an
  element.
- An argument passed to a `ref T` parameter is referenced implicitly; the
  signature is where mutation is declared.
- Every reference has a static root: the variable that bounds its
  target's lifetime. The compiler infers roots and rejects a reference
  that could outlive its root or be stored where it would. A `buffer T` is
  grow-only, so a reference into it stays valid as long as the `buffer T` does;
  an operation that shrinks a value invalidates references into it, and
  the compiler treats it as it treats a scope's exit. Two operations
  shrink: `trim xs`, which empties `xs` and gives the pages of its stack
  back, and assigning a whole new value to a growable `var`, which resets
  its stack and builds the value there.
- A scope's value, a block's, a branch's, an arm's or a case's, outlives
  the bindings the scope made, which its end drops, as a function's
  result outlives its locals. A reference into a variable-size one is a
  temporary of the statement, which holds its data stack until the
  statement ends; one into a fixed-size one is refused, and so is a
  value that holds references rooted in any of them, a record of a
  reference to a local or of a view mapped from one, since a bound
  value's references may point anywhere in the scope (`E021`, `x -> the
  arm's value`), as is a reference read out of one (`hb -> the block's
  value`). So is a reference into a temporary of the scope's statements
  that is a C local, a call's fixed-size result say (`a temporary -> the
  branch's value`). One that may be either of two roots holds the data
  stack of every binding of the scope, and is refused when either may
  be a C local of it, whichever the join kept. A statement's value,
  which no one uses, is refused nothing. A choice or a block whose
  fixed-size value the emitter copies, not two results nor one holding a
  Memory capability, is a copy in a temporary of the statement, and a
  call's result lies in its own: a slice of either, or of a part of
  either, is the temporary's, used in the statement and bound by no
  `let`, and a reference read out of either points where its references
  do. A slice of a choice of references is rooted in every branch's
  root.
- A known limitation of that rule, kept on purpose: it refuses more than
  it must, and its message can mislead, a person and an agent alike. A
  record of references unwrapped from an `opt` or a variant cannot leave
  the arm or `if let` branch that bound it, as its value, `let y =
  match o { Some x => x; None => RB { ref it } }`, rebuilt, `RB { x.r
  }`, or assigned to a binding outside it, though `x`'s references point
  where the scrutinee's do, outside it. The message names `x` (`x -> the
  arm's value`), as if `x` were at fault, and the same shape with a
  plain reference, an `opt ref T` in place of the record, is let
  through. A reference read out of such a record, `h.r` as the arm's
  value, is refused as the record is (`h -> the arm's value`), though
  it points where the scrutinee's references do. Such a
  record is used where it is unwrapped, or unwrapped with `try`, or the
  program keeps the reference itself, `opt ref T`, rather than a record
  of references. The precise rule would record what a bound record was
  bound to; it waits for a program that needs it.
- A shrink through a `ref` is the caller's too. A function that shrinks
  what a `ref` parameter reaches, by `trim`, by a whole new value written
  over it or over a growable part of it, by dropping, replacing or taking
  a Memory capability in it (section 4), or by passing it to a function
  that does, shrinks its argument at every call, and the call is refused
  under a live reference into what it shrinks, as the shrink would be in
  the caller (`E022`). The check is per field of a binding: a function
  that replaces `c.rings[k]` leaves a view rooted in `c.display` alive,
  so a program holds the views of one part of its state while it passes
  the whole by `ref`; a field of a field counts as its field, a part
  reached through a `var` reference as the whole, and so does a
  reference read out of a part, which may point into another part. A
  call through a `fn`-typed parameter, or of a function without a body,
  shrinks the whole of what each `ref` argument reaches that holds a
  Memory capability or grows, and nothing is shrunk through what such a
  call of a block returns, the caller's (`E022`, `the value is returned
  by body`).
- A shrink of a global is the caller's too. A global or a persistent root
  that can shrink, a variable-size one, which a `trim` or a whole new
  value resets, or one that holds a Memory capability, which a
  replacement drops, lives for the program, and the function that shrinks
  it sees only its own references into it. So a function that shrinks
  one, itself or by a call, shrinks it at every call of it: the call is
  refused under a live reference into it, as the shrink would be in the
  caller (`E022`, `gxs under r, by reset`), and under an argument for a
  `ref` parameter that reaches into it, which the function holds while
  it shrinks it (`gxs under argument 1, by f`). A value evaluated before
  the shrink in the same form holds the global as it holds a local's
  root (below, `gxs under a reference into it held elsewhere`). A block
  may not shrink a
  global, since the function it is given to may hold a reference into
  it across the block's call, and neither sees the other (`gxs in a
  block, which the function it is given to does not see`).
- A reference into a global that can shrink is held only where a shrink
  of the global sees it: by a reference binding, an argument or a
  result. It goes into no value, no other global, by an assignment or
  by the global's initializer, and nothing a `ref` parameter reaches,
  and it is joined with no reference into another
  root, by a branch or by a function that may return either, since a
  root says one place; an `if` or a `match` whose value is growable or
  holds a Memory capability, which the emitter takes by address, is the
  storage of whichever branch ran, a place, a block's value or a new
  value on a temporary, and joins them so, however it is used; nor is it
  a block's result, which the function
  the block is given to sees rooted in its parameter (`E021`, `gxs ->
  h.r`, `gxs joined with it`, `gxs -> the result of mk`, `gxs -> the
  block's result`); static data and a global that cannot
  shrink outlive it and join it, and a link into the global's own
  elements is the global's. So a shrink of a global is checked against
  references and no value, where a shrink of a local is refused under
  any value that holds references.
- A reference that went where no binding shows it keeps its root from
  shrinking (`E022`, `m under a reference into it held elsewhere`): one
  stored into the storage of another binding, made before the root too,
  or into its root's own, but as a `link`, until the root's scope ends;
  one in a field of a construction, while the value is built, which then
  holds it wherever it goes, and so a string a field borrows and a link
  a field takes into a global, whose bytes and target are read when the
  construction is stored; one in a value whose binding gave it up, by
  a move into a call, a store or another value, or by a drop, until the
  binding's scope ends, since the walk does not follow where it went
  (`b under w`); one in an assignment's or a push's value,
  while the place or the buffer is evaluated, which is after the value
  (section "The order of evaluation"), so that the link stored by
  `xs[f xs].next = ref xs[9]`, where `f` trims the buffer it is given,
  is refused, and so is the one by `gxs[g ()].next = ref gxs[9]`, where
  `g` trims the global `gxs`; the place a `send`'s channel is read from,
  a `sendraw`'s and every channel of a `select`'s cases too, and a
  `displaymap`'s or a `displaypresent`'s Display, a handle a shrink
  would drop, while what comes after it in the form is evaluated, whose
  move of the handle's binding is refused as well (`E027`, `w, which
  its form uses as a handle after this`), and so is an assignment over
  a handle in that binding, directly or through a reference bound to
  it, which drops it (`E027`, `x assigned over, which drops the handle
  its form uses after this`), and a call of a function
  that writes a handle there through a `ref` parameter (`E022`); a
  global's handle is held against a new one written over it, there or
  by a call (`E022`), and one reached through a reference stored in
  another binding's value is not held so yet; of a choice of places,
  `(if c then a else b).w`, each branch's binding is held, and where a
  branch names none, a call's reference or a block's own binding, every
  binding as long-lived, an unrelated one too: its shrink, its move and
  an assignment over a handle in it are refused, and the message says
  why (`E027`, `t while its form uses a handle from a place that may
  be one of several, which holds every binding as long-lived`); a value
  evaluated before a later part of its form, until the form is
  evaluated: an argument of `print` or `commit`, which uses it in place
  once every argument is evaluated, a growable value printed too and an
  `arr n byte`, which `print` reads as a `str` where it lies, and a
  function's result beside a later one, a value that holds a reference
  or a place given as a reference result too, so that `print bs[0..2] (f bs)`
  and `xs[0..1], f xs`, where `f` trims the buffer it is given, are
  refused, while a value copied out of the root, `print bs[0] (f bs)`,
  holds nothing; the view, slice or `arr n T` a `for` walks, while the
  loop runs, which reads it where it lies (section "The order of
  evaluation"), so that `for x in xs[0..1] { trim xs }` is refused; an
  argument, until its call returns, so
  that
  a later argument of the call that shrinks the root is refused, and the
  call's own shrink of what another argument reaches (`xs under argument
  1`) and a block argument's, which runs once every argument is
  evaluated. A call holds its arguments no longer, since a function
  keeps none past its return but in its result: into its caller's
  storage, what a `ref` parameter reaches, a block's parameters and
  what a block's call returns, it stores no reference rooted in a binding (`E021`, `v -> h.v`, `p ->
  p.v`), but as a `link`, which is how a pool points within itself, and
  starts no coroutine with one (section 4, "Structured").
- A reference that may be either of two, `if c then ref x else ref y` or
  the result of a function that returns either of two parameters,
  reaches both: a shrink of either is refused while it lives, and once
  it is stored, passed or built into a value, until the scope ends; it
  is no `link` (`E023`), nothing is shrunk through it (`E022`, `r
  reaches more than one root`), no reference is stored through it
  (`E021`), and a function's result, a record of references into two
  parameters too, is bounded by every parameter it may be.
- A reference read out of a value, a `ref` or `view` field or element of
  a record, an array or a variant, is rooted in the value, which bounds
  how long it lives, and reaches what the value's references reach,
  which the walk does not know, since a reference may be stored into the
  value anywhere in a loop. So nothing is shrunk through it or through
  what it reaches (`E022`, `h.b is read out of h`), no reference rooted
  in a binding is stored through it (`E021`, `x -> w.inner.r`), and a
  `var` reference bound to another is not retargeted to one (`E021`); a
  function's result that may be one is one, and a view mapped from a
  capability one reaches is rooted where the value is, a temporary for a
  value not bound (`E021`, `a temporary -> v`). A `link` read out of a
  pool is not one, since its target lies in the pool. A function that shrinks
  what a record of references reaches takes the reference itself, as a
  `ref` parameter.
- A record keeps a mapped object with its view. A field `f view T in g`
  of a `rec` is a view rooted in the record's own field `g`, a `cap
  Memory` declared before it, where `map`'s view is otherwise rooted in
  the binding of its handle and dies with the handle's move (section 4).
  A construction gives `f` a view rooted in a binding and moves that
  binding into `g`: the view goes into the record with its handle, and
  every binding rooted in the moved one is dead after, as the moved one
  is (`E027`); a view rooted anywhere else is `E021`. A view of the
  handle that went anywhere but a binding first, an argument of the
  call, a field of another value, a store, may still be held there, so
  that move is `E022`. The record's view
  is its own, so it does not bound where the record goes: the record is
  returned, kept in a table, put back through a `ref`, as any value
  holding a handle is; a view read out of it, `r.f`, is rooted in `r`
  and dies with `r`'s move or drop, and with a whole new value written
  over `r`, through a `ref` too (`E022`). Neither field is written
  after the construction, by an assignment, a `ref` or a `ref` argument
  (`E014`), so the handle leaves the record only with the record, and
  dropping the record drops the handle, where `sv` unmaps it. The
  record holds a view, so it is no message and no persistent value
  (`E024`). Each `map` asks `sv` (section 2, "The ABI, generated"): a
  program that uses an object again keeps its view, this way or in a
  local beside the handle.

```
-- A Memory object kept mapped: its handle and its view, which go
-- together wherever the record goes.
type Mapped = rec mem cap Memory, bytes view byte in mem

fn keep m cap Memory -> opt Mapped = if let v = map m then Some Mapped { mem = m, bytes = v } else None

fn main = {
  var kept = arr 2 opt Mapped
  kept[0] = keep (try memcreate 4096)
  for i in 0..3 {
    if let k = kept[0] then {
      k.bytes[i] = byte (i + 1)
      kept[0] = Some k
    }
  }
  if let k = kept[0] then print "kept: " k.bytes[0] " " k.bytes[1] " " k.bytes[2] "\n"
}
```

`keep` maps once and returns the handle with its view; `main` keeps
the record in a table, takes it out at each use and puts it back, and
maps nothing again.
- A `link T` field reads as `ref T`, resolved from the field's own
  address. Assigning a `ref T` to it stores the offset; the target must
  lie in the same array or pool, which is checked. A target that begins
  at the field itself, a `T` whose first field is the link, has no
  offset, since 0 is `None`, and storing it ends the cell with a
  message, as storing an offset past 2 GiB does.
- An `opt` in a condition is narrowed in the branch it guards, and after
  `assert r`: a `let` or a parameter named bare, or a field of one
  reached through no reference, `n.mine` or `o.n.mine`. Such a field is
  not written through its `let` or parameter, and a view of one reaches
  only elements, which a narrowed field is never reached through
  (`xs[0].mine` is not narrowed), so nothing in the branch can change
  it. A `var` is not narrowed,
  nor a field reached through a `ref`, nor a field whose value is itself
  an `opt`; `if let` binds those. A handle in a narrowed field is used in
  place, `map n.mine`, and stays the record's (section 4): that is how a
  program reads a message that carries a capability only sometimes.
  `match` with `Some x` and `None` also works. A record received into a
  `var` gives the handle up instead: `if let t = n.mine` takes it, and the
  field is `None` after (section 4, a take).
- References are read-write but for `slice T`, which is read-only:
  an element of one is not written, referenced or given to a `ref`
  parameter (`E014`), and one is no `view` (section 3, "Slices"). A
  `ref` of a slice is none (`E025`): a slice is passed as itself.

The binary search tree in one grow-only array, with 12-byte nodes:

```
type Node = rec key int, left opt link Node, right opt link Node

fn insert pool ref buffer Node, key int = {
  if pool.len == 0 then {
    push pool Node { key, None, None }
    return
  }
  var cur = ref pool[0]
  loop {
    if key == cur.key then return
    let next = if key < cur.key then cur.left else cur.right
    if next then {
      cur = next
      continue
    }
    let leaf = push pool Node { key, None, None }
    if key < cur.key then cur.left = leaf else cur.right = leaf
    return
  }
}
```

`cur` is a reference the `push` cannot invalidate, `next` is an `opt ref
Node` that `if` narrows, `cur = next` retargets, and `cur.left = leaf`
stores an offset.

### The ABI, generated

`cell/sys.h` stays the single source of truth for every number: the
emitted C includes it and names each op and constant as `cell/` does, so
the compiler parses no header and holds only the `sys` surface, one
function per op, with the ring behind it:

| op | signature |
|---|---|
| `NOP` | `fn nop -> int` the slot's result, 0 |
| `WRITE` | `fn write b str` |
| `EXIT` | `fn exit code int` |
| `CLOCK` | `fn clock -> int` |
| `MEM_CREATE` | `fn memcreate size int -> opt cap Memory` `None` when `sv` refuses: no room in the machine, in the slot's share of memory or in its table, or a size that is not a positive number of whole pages or is past `SYS_MEMORY_SIZE_MAX`. How much room there is depends on what other cells hold, so the refusal is the program's to meet; `try memcreate n` ends the cell with `memcreate failed` |
| `MEM_MAP` | `fn map m cap Memory -> opt view byte` `None` when `sv` refuses the mapping: the cell's window region has no room for the object, whose size was its maker's choice and may be another cell's, or the cell holds as many mappings as it may at once. A map takes a page of the cell's RAM for a table where its part of the window region has none yet, and a cell whose share of memory is spent ends at that page, as it does at a data stack's; `try map m` ends the cell with `map failed`. Each map asks `sv`, and the runtime installs the object's pages again, so a program that uses an object again keeps the view it got: in a local beside the handle, or with the handle in a record (section 2, "Binding and references", `in`). The view is rooted at the handle: the view dies with the handle's drop and with its move (`E022`), since the next holder may drop it and `sv` unmaps it where it leaves the cell; a function that returns the handle may have mapped it, since its references are gone at the return, and a construction that moves the handle into the field an `in` field names takes the view along |
| `CHANNEL_CREATE` | behind `channel T` and `channel T n` once a handle of the channel leaves the cell (section 4): the depth `n`, at most `SYS_CHANNEL_DEPTH`, SEND on one endpoint and RECV on the other; until then a channel is the cell's own and no op is involved |
| `MSG_SEND` | behind `send` on a channel that crosses cells: the value's bytes as the payload, an `arr`'s elements alone, and its handles as the message's capabilities, placed by the type's descriptor (section 3); true at once, or the sender parks until `TAKEN`; false when no receiver is left, when every slot of the queue is used, or when `sv` will not carry the value's handles on that channel (section 4). The raw form is `fn sendraw ch cap Channel, msg str, gift opt cap Memory -> bool`, the bytes with a READ clone of the gift as the message's one handle (`CAP_CLONE`, docs/mailbox.md 5), the giver's handle and mapping kept; false when the peer's queue is full or its direction is closed |
| `MSG_RECV` | the scheduler's: one credit per coroutine parked in `recv` on a channel that crosses, pushed, so that the `WAIT` carries it (docs/mailbox.md 4) |
| `CAP_CLONE` | `clone m` of a `cap Memory`, with READ: a second handle that reads and never writes, so a `store` through its mapping ends the cell with a fault record (`tests.readonly`); and behind a channel's handle that leaves the cell while another holder of the same side stays. `clone` of a `wchan` or `rchan` counts in the cell and is no op |
| `SPAWN` | `spawn f args -> opt cell` (section 4): the entry is `f`, the arguments' record the first message, their handles its capabilities, and the cell's word when the spawn names it; `spawn` returns once the cell's `STARTED` or `ENDED` is on the Cell handle, and ends the cell when the cell ended in its start; `None` for `SYS_E_BUSY`, a table a live named cell holds or a store the replicator writes, the arguments' handles dropped |
| `STARTED` | the runtime's, rung in every program just before its entry, after its persistent roots and its globals' initializers (lang/emit.c, `cell_starts_itself`): what a spawner's `spawn` waits for (section 4) |
| `WAIT` | the scheduler's (section 4), when every coroutine is suspended and one waits on a channel that crosses or in a `spawn`: the events of the completion queue go to their channels and their spawns, a message verified as the channel's `T` (a malformed one is dropped and counted) |
| the boot endpoint | `endpoint T -> wchan T, rchan T`, the Channel `sv` gave the cell at boot (section 4); `T` is a message type that crosses cells (section 3), one for the program (`E008` for a second), and a C peer's payload is an `arr byte`; its record is made before `main` runs, so that what the peer sent first is kept for the first `recv`; a cell with no boot channel ends with a message |
| `DISPLAY_INFO` | `displayinfo T d -> opt T`, `d` a `cap Display`: the mode and the last frame shown, `struct sys_display_info`, read as a `T` the way `decode` reads bytes, so a program names its fields (`type Mode = rec w u32, h u32, pitch u32, format u32, period u64, frame u64, shown u64`); `T` is fixed-size, flat and holds no handle, and the C compiler holds it to the report's 40 bytes. `None` when `sv` refuses, which a capability the sender called a Display and is none brings about (section 3, "Messages are flat"); `try` ends the cell with `displayinfo failed` |
| `DISPLAY_MAP` | `fn displaymap d cap Display, k int -> opt view byte` frame buffer `k`, 0 or 1, mapped and rooted at the handle as `map`'s view is; the same view again for a buffer mapped before. `None` for another `k` and when `sv` refuses: a Display without WRITE, or none |
| `DISPLAY_PRESENT` | `fn displaypresent d cap Display, k int -> opt int` buffer `k` becomes the next frame, whose number is the result. `None` while the frame before it is not on screen yet (`SYS_E_FULL`), which a frame event says when it is, and for the refusals `displaymap` has |
| `FRAME`, an event | `frames T -> rchan T`: the cell's frame events, one per frame of its presents that reached the screen, each `SYS_EVENT_FRAME`'s three `u64`, the frame, when it was shown and the period, read as a `T` as a message is, which the C compiler holds to 24 bytes (`type Shown = rec frame u64, when u64, period u64`). One `T` a program (`E008` for a second); the record is made before `main` runs, so no frame is lost before the first `frames`, and it is the cell's for its life, as the boot channel's: another `frames T` gives another handle of it and drops reach nothing. A frame waits in the record until a coroutine receives it, `SYS_CQ_ENTRIES` of them at most; one more drops the oldest, as `sv` drops the oldest input record, so that events nobody reads never stop the messages behind them on the completion queue |
| `INPUT`, an event | `inputs T -> rchan T`: what a person does, `SYS_EVENT_INPUT`'s `struct sys_input`, a pointer's move, a button, a wheel's distance or a key (docs/m5.md 3), read as a `T` as a message is, which the C compiler holds to the struct's 32 bytes (`type Record = rec kind u32, code u32, value i32, x i32, y i32, reserved u32, time u64`). The events come to the cell while it holds a `cap Input` with READ, which arrives in a message and has no op of its own: a program keeps it for as long as it is to hear them. The rest is `frames`': one `T` a program, a record made before `main` and the cell's for its life, whose oldest record goes when it is full. It holds `SYS_INPUT_QUEUE` records, what `sv` holds for a slow holder: the scheduler reads the completion queue out before a coroutine runs, so a burst of records waits in the record where a C cell would leave it in `sv`'s queue. Moves count among them, where `sv` keeps a slow holder's latest move beside its `SYS_INPUT_QUEUE` others: a program that leaves a long run of moves unread loses an older button or key that `sv` would have kept |
| `CAP_DROP` | `fn drop c cap Any`, what the last handle of a side of a channel that crosses does at its drop, and the drop of a `cell`, which ends the cell it names; the boot endpoint's handles drop nothing, since the Channel is the cell's for its life |
| bytes, no op | `fn decode T b str -> opt T` the bytes as a value when they are one (section 3), `T` fixed-size; `fn encode v T -> arr byte` a flat value's bytes, the inverse; `fn store b view byte, off int, v T` a fixed-size flat value's bytes at `off`, bounds-checked, after a `dmb ish`, so that a reader who sees them sees every write before them; `fn load T b str, off int -> T` a number at `off`, bounds-checked; `fn sha256 b str -> arr 32 byte` the content address (lib/sha256.c) |

Consecutive `sys` calls whose results the program does not read before the
next are pushed and flushed with one doorbell, which is what `hcall_push`
and `hcall_flush` do by hand today: two or more such calls in a row in one
block, or a loop whose body is only such calls without a `view` argument,
with the flush after the loop. A call alone, or one whose result is read,
is one slot and one doorbell with its result checked. `ticks` and `hz`
read the counter and are not ops.

The emitted C (lang_plan.md A4) is one file against `cell/`: a `rec` is a
struct, an `enum` a byte tag and a union, an `opt` of a value a tag and
the value, an `opt` of a reference the pointer with null for `None`, a
counted `arr` a struct around the array, a `view` a pointer and a length, two
results a struct; each function instance is a C function, except one with
block parameters, which is inlined at its one call site with its blocks
inlined where it calls them. Integer arithmetic is checked with the
compiler's overflow builtins, a divisor and every index are checked, and
a failed check writes `<fn>:<statement> <what>` and takes the `brk #0`
path `panic` takes, so the fault record names the site. `print`
evaluates its arguments, then one `WRITE`: the prelude's printers
(the root namespace of `src/`), which every program has, format them into a
buffer of one page in static data, which one `write` empties, a page at
a time when the text is longer, so a `print` is one doorbell unless its
text is longer than a page; a `print` of literals alone is a `write` of
their one literal, joined at compile time, and is pushed as a literal's
`write` is. A string literal is a `str` borrowing its bytes in static
read-only data, and binding it copies nothing and takes no data stack.
A variable-size value (an `arr`,
a `buffer` without a count, a `packed` enum, anything holding one) lives at the base of its
data stack (section 3) and is reached through a pointer to its fixed
prefix: an `arr` or `buffer` without a count is its length, with the elements following it
in memory; a local, a parameter, a temporary and a result of such a type
are that pointer, a field of such a type is the prefix inline, and a
`ref` to one is the same pointer. `WRITE` of bytes that lie on a data
stack goes through a page of RAM at a time, since a stack is an address
`sv` does not know (docs/stacks.md 1); a literal, a counted `arr` and a mapped
object go straight, and only a literal is pushed.

### Raw code

The cell runtime does seven things a safe language cannot say: system
registers (`msr`, `mrs`); barriers (`dmb`, `dsb`, `isb`); TLB maintenance
(`tlbi`); stores to Device memory at a constant address (the doorbell);
memory that `sv` reads and writes behind the program's back (the ring,
the completion queue); data at an alignment and in a section (page tables
at 4 KiB, the vector table at 2 KiB); and code that runs before there is
a stack or an MMU. The language has a `raw` subset for the first six,
and the seventh stays in assembly.

- `raw fn` marks a function that may use the forms below. A `raw fn` is
  the trusted base: every certificate that depends on one names it. The
  compiler refuses `raw` outside the runtime package, so an app cannot
  write one.
- `asm "..."` with operands bound by name: `asm "msr sctlr_el1, {v}" v`.
  Emitted as the C compiler's inline assembly, which is what `cell/` uses
  today. The mnemonics are the architecture's, not a dialect of ours.
- `at addr T` treats an integer address as a place of type `T`. Every
  access through it is volatile and unchecked; it is how the ring, the
  doorbell and the completion queue are reached.
- `align 4096` and `section "..."` on a `global`, for page tables and
  anything the linker script places.
- A `raw fn` uses only fixed-size values: it may run before any data
  stack exists.
- `_start` and the exception vector table stay in `.S`: the first
  instructions run with the MMU off, no stack and an exact register
  state, and a vector entry must save registers before it touches any.
  The language's guarantees begin after them. That is about 150 lines
  today, and it does not grow.

Nothing changes in the toolchain: the language emits C, clang's
integrated assembler assembles the `.S` files as it does now, and lld
links. An assembler of our own, as Go has, buys nothing until a compiler
runs inside a toolchain cell. `sv` in the language is the same subset plus
`svc`, and is where the root checker would pay most, on untrusted input;
docs/project.md decision 9 holds until the compiler exists.

### Two programs

The shape of `tests.hello` (its `main` holds the whole benchmark): a `nop`
whose result is read is synchronous, a loop of bare `nop`s is pushed and
flushed once.

```
fn main = {
  write "hello from cell\n"
  let n = 1000000
  let t0 = ticks ()
  for i in 0..n { assert nop () == 0 }
  let t1 = ticks ()
  print "sync " ((t1 - t0) * 1000000000 / (hz () * n)) " ns per round trip\n"
  for b in 0..1000 { for i in 0..1000 { nop () } }
  exit 0
}
```

A cell that answers messages, the M1 shape:

```
type Msg = enum Ping n int | Pong n int

fn main = {
  let out, inbox = endpoint Msg            -- the endpoint sv handed this cell at boot, typed: a wchan to the peer and an rchan from it
  loop {
    if let m = recv inbox then match m {    -- recv verifies the bytes before they are a value
      Ping n => try send out (Pong { n + 1 })
      Pong n => {
        print "pong " n "\n"
        exit 0
      }
    } else exit 1                          -- None: the channel is closed
  }
}
```

## 3) Memory: data stacks, roots and persistence

A program has the native call stack, static data and N data stacks, where
the compiler computes N over the call graph. A data stack is a region of
address space holding one value, at its base, so the value's length is
the stack's top: growth writes past the length and adds one, with no
capacity check, nothing ever moves, a scope's exit stores nothing, since
the next value on the stack starts at the base again, and `trim` is the
explicit call that gives a stack's pages back. References carry a static
root and may not outlive it. That is the whole of memory safety: no
annotations, no `unsafe`.

A cell owns its stage-1 page tables, so address space is free and RAM is
the budget:

```mermaid
flowchart TB
  subgraph low["TTBR0, volatile: rebuilt on every boot and every hot reload"]
    DEV["0x0900_0000 doorbell, Device memory"]
    RAM["0x4000_0000 cell RAM, 511 GiB of address range, identity-mapped#59; binary, native stack, ring, boot info, free page pool"]
    WIN["0x80_0000_0000 window, 512 GiB#59; Memory objects mapped by capability"]
    S0["stack 0 at 1 TiB#59; 2 GiB of VA, one page mapped per first touch#59; the 2 GiB above it are never mapped and are the guard"]
    S1["stack 1 at 1 TiB + 4 GiB ..."]
    SN["stack k at 1 TiB + 4k GiB, k < 64"]
  end
  subgraph high["TTBR1, persistent: 2 MiB blocks mapped where the runtime chooses (docs/m2.md)"]
    P0["persist doc, a root whose type is not fixed-size (A8b)#59; a run of the space slots whose blocks are a space of its own"]
    P1["the default store#59; root 0 a tree: every fixed-size root an entry (A8a)"]
  end
  RAM -- "page pool backs" --> S0
  RAM -- "page pool backs" --> S1
  RAM -- "page pool backs" --> SN
```

- **Reservation is a page-table entry, not a syscall.** Stack k lives at
  VA 1 TiB + 4k GiB, past every guest-physical address: entries 4k and
  4k + 1 of a level-1 table of the stacks' own, with entries 4k + 2 and
  4k + 3 left invalid as a 2 GiB guard, as wide as the stack, so that a
  store to any byte of an element that begins in the stack cannot land
  in the next one. The RAM identity map keeps
  its 2 MiB blocks; a stack's pages are RAM pages mapped a second time
  with RAM's attributes and execute never, through two level-2 tables per
  stack, constants of the level-1 table pointing at zero tables in
  `.bss`, and level-3 tables taken from the pool as needed, the pattern
  `cell/mmu_window.c` already uses to install 4 KiB pages at run time. The
  reasons are in [docs/stacks.md](stacks.md); the constants are
  `SYS_DATA_STACK_*` in `cell/sys.h`.
- **Growth is a stage-1 fault handled inside the cell.** Generated code
  writes past a value's length and adds one, which moves the stack's top,
  with no check. The first touch of an unmapped page takes the
  synchronous exception from the current EL to `cell/vectors.S`. When
  `ESR_EL1` says Data Abort from the current EL with a translation fault
  at level 2 or 3 and `FAR_EL1` is in a declared stack's usable 2 GiB, it
  takes a page from the pool (and a level-3 table
  page if the level-2 entry is invalid), writes the descriptor, `dsb`,
  and `eret` so the instruction retries; the entry goes from invalid to
  valid, so no break-before-make. Anything else, a touch in a guard
  or in an undeclared stack included, takes the existing path: fault
  record, `PANIC`, `sv` prints it. The classification is assembly with
  two registers stashed in `TPIDR_EL1` and `TPIDR_EL0`; the page-in is C
  (`cell/stack.c`), so the handler saves the caller-saved registers on
  the native stack it was entered on, and `cell_fault_depth` still
  catches a fault inside the handler. No VM exit is involved: a stage-1
  fault is resolved at EL1. The first touch of each RAM page in a cell's
  life is also the host's first touch of it: on the Mac, one fault per
  2 MiB block that KVM resolves with a huge page, and one the outer
  hypervisor resolves for about every second 4 KiB page. Measured
  (docs/stacks.md 7), that costs twenty times the page-in and would only
  move to startup if `sv` pre-populated the memslot, so it does not.
- **The pool.** Free RAM is the pages from the end of `.bss` up to RAM's
  end at 512 GiB, but the last block of RAM's first GiB, which holds the
  native stack's guard and then the native
  stack, 1 MiB below `SYS_STACK_TOP`, which makes the native stack's
  size a fixed constant; the ring and boot info sit
  above that, and the pool steps over the block. `sv` commits the pool's
  units past the binary's word at the cell's first touch of each, in
  order (docs/stacks.md 6), so what a program's stacks may hold is the
  machine's memory and its slot's share to say, and no constant's. The pages never handed out go upward from `.bss`, and the
  pages `trim` gives back are a stack kept in those pages, taken from
  first, the last given back the next out (docs/stacks.md 3). One page per
  fault, `SYS_DATA_STACK_PAGES_PER_FAULT`, set by the measurement.
- **Fixed limits.** At most 64 stacks per cell: the static need is checked
  at compile time and a coroutine's need is taken at `go` (below); 2 GiB
  per stack, which is the most one value on a stack can grow to; two level-2 tables per stack, 128 of them in `.bss`; at most 1,024 level-3 table pages a stack, one for each 2 MiB
  that holds a page, which trim keeps by giving an emptied table back. Running
  out of pool ends the cell with the stack's index and depth in the
  message, and so does a block of the pool that `sv` refuses at its first
  touch, past the slot's share of RAM or the machine's room (cell/sys.h,
  `SYS_CELL_RAM_SIZE`): a program sees it as its cell's end. `trim xs` is the one explicit way to give pages back: it
  empties `xs` and calls `cell_stack_trim(k, top)`, which unmaps every
  page above the value's header and returns it (valid to invalid, so with
  TLB invalidation by VA), with `k` and `top` computed from the value's
  address. Nothing trims at a scope's exit: the pages a value touched stay
  mapped for the stack's next value, which starts at the base again, and
  a trim costs 124 ns a page (docs/stacks.md 7). Nothing allocates after
  startup except these page maps, and they come from a fixed pool. A
  program declares its count as the symbol `cell_stack_count`, which the
  emitter defines from the stack report's count.
- **Measured before it is believed** (AGENTS.md 2.5): one page-in fault
  inside the cell, 106 ns on the Mac; a first touch that also faults
  below the cell, about 2 µs per page and 750 µs per 2 MiB block, which
  pre-population would only move; growing by 1 MiB, 23 µs on RAM the cell
  has touched. In docs/measurements/lang-b1-data-stacks.md and
  docs/stacks.md 7. The exception path is this
  design's hot path, and the numbers set the pages-per-fault constant
  to 1.
- **Stacks are a coroutine's (lang_plan.md A6b).** The stack numbers the
  compiler assigns are relative to a coroutine root's base: `main` and
  everything it calls directly count from 0, and a root that
  `go` starts has a need of its own, computed the same way over what it
  calls. `go` takes that many consecutive stacks from the free list and
  the frame keeps the base, so a stack's address is the base plus the
  static number, one add in the emitted C; a finished or canceled
  coroutine trims its stacks and returns them, after `await` has copied a
  variable-size result into the awaiter's binding. No two live coroutines
  share a stack, so a variable-size value may live across a suspension
  point. The 64 stacks
  bound the static need plus the needs of the coroutines live at once; a
  `go` with no stacks left ends the cell with the root's name and need in
  the message, and the suspension report names each root's need
  (section 5). A function a root calls that is inlined into it (one
  that suspends, or takes blocks) runs on the root's stacks, above the
  root's need; a plain function it calls runs on its static stacks, which
  lie above everything the starter holds, since nothing suspends inside
  it. A program with coroutines declares every stack to the runtime
  (`cell_stack_count` is 64), since the handler refuses a touch of an
  undeclared one (docs/stacks.md 4); the static count is the report's.
  Raising 64 is a page-table constant, to 128 with the level-1 table
  the stacks have: their base is above the IPA space (docs/stacks.md 1).
- **Persistent roots (lang_plan.md A8).** `persist name T` declares
  state that outlives the cell. A root of a fixed-size type is built
  (A8a), and so is one whose type is not fixed-size, a `buffer T`, an
  `arr T` or a `packed` in it (A8b). A root declares no capacity, since it
  reserves address space as a data stack does (docs/project.md, item
  10).
  - **Its name.** A cell is started under a name in one namespace with
    the source graph, `cell.foo`, and a root is kept under that name
    and its own name relative to the program's namespace: `persist
    brush float;` in `apps.sketchpad.settings`, in the program
    `apps.sketchpad.main` started as `cell.foo`, is
    `cell.foo.settings.brush`. A root in a namespace outside the
    program's keeps its full name, and a program in which two roots
    come to one name is refused when it is compiled. Built (A8a): the
    instance's name is the table the root is in, and the root's key in
    it is its name relative to the namespace of the program's root
    function, or its full name outside it (`lang/names.c`,
    `root_key`); two roots of one key are `E033 lib.k:0 Persist a.lib.k
    and lib.k are both kept as lib.k`, and so is a key longer than a
    tree's, 510 bytes. The table is the cell's default store, which
    `sv` names by the cell's name (docs/kv.md 5): the binary path or the
    label a started cell was started under, or for a named spawn the
    chain of words from the started cell it was spawned under, from
    which `sv` derives its table, so that no start's name reaches a
    spawned cell's table, whatever `.` the name holds (section 4,
    "Actors"; A8g). The table has one writer, the cell that holds its
    store: a program with a root says so in its binary (cell/sys.h,
    `SYS_BINARY_ONE_WRITER`), and `sv` refuses a start of it while a
    capability with WRITE to the store is held other than the
    replicator's (docs/kv.md 5), with a line on the console, `<name>:
    not started: cell <n>, started under its name, holds its store with
    WRITE`, and `SYS_E_BUSY` to the starter, which `garden load` says.
    So a second start of a program under one name is refused until the
    first has ended, as two cells spawned under one name cannot both
    live, since a spawn under a live cell's name is `None`; no two cells
    of the program write the store at once, which nothing would order,
    and only its one writer formats it at a first start or makes the
    objects of a start that finds none. A cell the program spawns
    without a name reaches no root (section 4) and writes no table, and
    is given its binary's store with READ alone; a start under `fork=`
    gets a fork of the store that nobody holds. What `sv` does not
    refuse is another binary, one without a root or built before the
    flag, started under the program's name: it gets the store with
    WRITE as two C programs of one binary do.
  - **Where it is kept.** A root of a fixed-size type is an entry in
    one key-value table per instance (docs/kv.md), keyed by its name:
    read before `main`, read and written as plain memory, written back
    by `commit`. Entries merge between a person's machines one by one,
    the last writer's winning (docs/concurrency.md 5.1). Built (A8a):
    the table is root 0 of the cell's default store as a tree
    (docs/kvt.md), which is what the replicator carries to another
    Garden and merges by entry (docs/kvr.md); the entry's bytes are
    docs/store.md, "A persistent root's entry", the root's bytes behind
    a header and the root's schema, its hash in the header. The program's
    own cell reads every entry before the globals' initializers and
    `main`; a root with no entry is its zero value, an entry of the
    program's schema is read as it is, one of another schema by the rules
    of "A type that changed" below, and an entry of another version or
    size, or whose bytes are not a value of the type, which the read
    checks as `decode` checks a message, ends the cell with a line that
    names the root, `persist count: its entry is not a value of its
    type`. The root is static data, as a fixed-size global is, so a
    read or a write is a load or a store. An entry the replicator merges
    while the cell runs (docs/kvr.md 5) is in the table and not in the
    root, which the cell read at its start: the cell sees it at its next
    start, unless it commits the root before then, which writes its own
    value at a later clock and so wins. A root whose type is not
    fixed-size gets a memory object of its own (A8b): a stack whose
    region is a space (docs/m2.md section 4), mapped in the high half at
    an address the runtime chooses, so the same root may sit elsewhere
    next boot. Its pages do not merge, so one machine writes it at a
    time. Which of the two a root is, the compiler knows from its type;
    a `slice` is to count as its 16 bytes there, so that a record with
    strings stays an entry ("Slices", below).
    The sign bit still tells the two halves apart. Every root is opened
    before `main` runs: a cell whose roots are not on this machine yet
    waits in its start, where whoever started it sees that, and the
    program has no failure path for its roots. Built (A8b): the root's
    entry holds the id of its object, a space whose first 64 bytes are
    a header with the root's schema hash and the id of the store whose
    table names it, its value after them (docs/store.md, "A persistent
    root's object"). The object is mapped at a run of the space slots
    (cell/cell.h, `cell_space_run`), an equal share of the 1,792 the
    default store leaves to each such root of the program, at most 32 of
    them (`E033`), and the root is a pointer into it, read and written as
    a variable-size global is. A start that finds no entry for the root
    makes its object, empty, with its header, puts the entry and commits
    both in one transaction without `SYNC`, so that they reach the drive
    in one flush; then the root is its type's empty value, as a root
    with no object would be, until a commit. Decision: made at the start
    that finds none and not at the first `commit`, since the root's
    address may not move while the cell runs and nothing but a space
    could hold its growth until then. The object is made under the
    table, which owns it, and is new until the commit that names it
    (docs/store_plan.md 13): a start that ends before that commit leaves
    nothing, the object going with its last handle or at the store's next
    open. The first start costs 0.2 ms of `sv`'s commit for one root,
    1 ms for 32, with no wait for the drive. Waiting for an object that
    is not on this machine is not built, since nothing carries objects
    between machines yet: the start ends the cell, `persist doc: its
    object is not on this machine`, and so does one whose object no open
    through its table finds, one made before objects had owners or a
    fork's original's. A store mapped without `WRITE`, which `sv` gives no cell
    today, ends the start that has an object to make, `persist doc: the
    store is mapped without WRITE, so its object cannot be made`. A cell
    on a fork of its store (`fork=`, docs/m2.md 5) finds the forked
    table naming the object of the store it was forked from, which the
    fork does not copy and does not own, and ends at its start, `persist
    doc: its object is not on this machine`, before it writes anything;
    one whose forked table names none makes its own, which the fork's
    table keeps.
  - **What an object is trusted with.** An entry may come from another
    Garden, so A8a checks every byte of it. An object never does: the
    replicator carries the entry and not the space, the space is made
    and written by this program on this machine, and `sv` hashes every
    block it writes and ends a cell that loads one whose hash fails. And
    an object may be gigabytes, which a check of every byte at every
    start would load from the drive, where a start now loads a block at
    its first touch. So the start checks the entry, the object's header,
    its schema hash and table against the program's, and the value's
    extent, its lengths and tags read as `g_size` reads them and each
    compared before it is multiplied, against the object's blocks and
    the root's run (`g_fits_<type>`, lang/croot.c), which keeps every
    index the program checks against a length inside the object. It
    does not check a tag or a link inside an element, nor does `commit`
    check one: a link the program left dangling, after a `trim` of the
    buffer it pointed into, reads back as it was committed, as the running
    program would have read it. A rewrite of an object of an earlier
    form reads the whole value (A8c, "A type that changed", below):
    every length it reads is checked against the old object's blocks
    before it is used, an `opt link` that lands on no value, such a
    dangling one, is written as `None`, and a bare `link` on none, which
    has no `None`, ends the cell at the rewrite. What remains is another writer: the object is
    made under the program's table, its default store, and opened by its id through it
    (docs/store_plan.md 13), so a cell that learns the id opens it only with a handle of the
    table, which the program's own cell holds with WRITE and its unnamed spawns with READ, and
    the replicator, which opens any space.
  - **What may persist.** A type with no `ref`, `view` or handle at any
    depth (`E024 held:0 NotFlat Held holds wchan int`), since a
    capability is this cell's and this run's, with a zero value, which
    is what a root holds before anything was committed (`E033 node:0
    Persist Node has no zero value`), and for a fixed-size root a value
    an entry holds, at most 1,048,495 bytes. A fixed-size root may hold
    links: a link's target is a part of the root's own value, which a
    copy keeps, and an entry's bytes, which may be another Garden's, are
    checked as `decode` checks a message's, each link landing on a value
    of its type ("Messages are flat" below). `commit` checks every root
    it names the same way before it writes anything, and ends the cell
    where a link the program left lands on what is no value now, an
    element past a counted buffer's length, so that a stored root always reads
    back.
  - **`commit a b`** writes back the roots it names and makes them
    durable: a statement, and a builtin as `push` is, of one or more
    roots each by its name and whole (`E019`), since an entry is a
    root's whole value; `commit a, b` is `E013`, `commit a, b: the
    comma ends the call; write commit a b`, where it would commit `a`
    alone. Built (A8a): one write transaction of the
    table, every root named put at the transaction's clock, then
    `COMMIT` of the store's space alone with `SYNC`, so that the
    statement ends with them on the drive, and a store with no room
    ends the cell with a line that names the root. What was not
    committed is gone at the next start. Built (A8b): a root that is an
    object has its entry put again in the same transaction, so that the
    commit's clock names this machine's object, and its space is in the
    same `COMMIT` as the store's, one transaction for every root the
    statement names, which waits for the drive with `SYNC` as A8a's
    does. What was not committed is gone at the next start, an object's
    growth with it: its blocks read as they were committed, a block it
    grew into reads as zero, and its value's lengths are the committed
    ones. `trim` of a root's buffer empties it and keeps its blocks, since
    `sv` has no op that shrinks a space.
  - **A spawned cell (A8g), built.** A spawn whose function reaches a
    root names its cell (section 4, "Actors"), and `sv` gives the cell
    its table, the store of its name, which its start reads as the
    program's own cell reads its own: every root of the program, before
    the initializers, from that table, a root that is an object made
    there at the cell's first start (A8b), so that the same program's
    cells keep each its own value of every root. A spawn that names no
    cell gives it no table and its start reads no root. Decision: every
    cell with a table reads every root, and not only those its entry
    reaches; reading those alone waits for a program in which only some
    of its cells keep an object. A global whose initializer reaches a
    root names every spawn of its program, since every cell runs the
    initializers: such a program's pool of workers from one function
    meets `None` from its second spawn while the first lives. A spawned
    cell is never forked: under `fork=` its spawner runs on a fork of its
    own table and the named cell on its real one, which changes for
    good where the spawner's fork does not, so a run that must leave the
    store as it was uses `incognito=1`.
  - **Growth (A8b).** `push` and every other operation that grows a root
    ends the cell, with a message that names the root, when the store
    has no room for it after `sv` has evicted what it may
    (docs/project.md, item 10). A program that must not end there asks
    first: `reserve xs n` says whether there is room for `n` more
    elements of `xs` and holds that room, so that those `push`es cannot
    fail. It is a builtin, as `push` and `trim` are, and no keyword; it
    is built when a program needs it. Built: growth writes past the
    value's length as on a data stack, with no check. A touch of a
    block of the root's run that has no mapping is a translation fault
    at level 2 in the high half, which the runtime resolves inside the
    cell as it does a stack's page (cell/vectors.S, cell/mmu_space.c):
    it maps the block, one hcall, and when `sv` refuses the map because
    the block is past the space's end, grows the space to it and maps
    it, three or four, and the instruction retries. A block is
    mapped at its first touch, a read's too, so that a start maps what
    the program touches; the doorbell those hcalls ring also serves any
    slots the interrupted code had pushed and not rung. Measured
    (docs/measurements/lang-a8b-growable-roots.md): a megabyte of `push`
    into a block the space did not have, its first touch `sv`'s first
    load too, 3.3 to 3.6 ms where a volatile `buffer`'s on fresh RAM is
    1.4; over blocks mapped and clean since a commit, where the host
    tracks the first write to each page, 1.6 ms; over blocks written
    since, 1.1 to 1.2 ms, a volatile `buffer`'s on mapped pages; and a
    commit of it with `SYNC` 13.5 to 18 ms, the wait for the drive most
    of it. The limits, each a line that
    names the root, then the fault record: the root's run, `persist r0:
    grew past its run of 55 blocks of 2 MiB`, after which a guard of
    slots, one more than the root's elements fill, is never mapped, so
    that no store of an element lands in the next root's run, and since
    the runtime's `memset`, `memcpy` and `memmove` store upward
    (cell/mem.c), `memmove` but for a destination that starts inside its
    source, a copy longer than the run touches the guard before anything
    after it; the
    space's 2,048 blocks; the cell's 2,048 windows; and `sv`'s own,
    which `sv` ends the cell at with its line: a store that would make
    its slot hold more than its share of the block pool's units dirty,
    256 of 2 MiB (cell/sys.h, `SYS_DIRTY_SHARE`), or its space more than
    one `COMMIT` writes, 1,024 of every slot's together; and a block it
    has no unit of the pool to load into, every unit holding writes not
    yet committed or pinned. Growth before a commit holds those units,
    so a root that grows by more than 512 MiB between two commits ends
    at its share: a program that grows a root that far commits on the
    way, which makes the units clean and `sv` free to evict them.
  - **A type that changed (A8c), built.** A stored
    root's type changes by three rules, and under them a program reads
    a value an earlier form of the type wrote and one a later form
    wrote, with no version number and no function that converts:
    - a type keeps its meaning once a value of it is stored;
    - a record gains fields at its end and an enum gains variants at
      its end, and neither loses one: a field no longer used is marked
      `deprecated`;
    - a field's name and its type do not change. That is shallow: the
      rec or the enum that is a field's type may gain fields and
      variants of its own.

    The example is in the words of A11 and A12, a `str` for a string:

    ```
    type User = rec name str, age int                                  -- day 1
    type User = rec name str, age int deprecated, born int             -- day 2
    type User = rec name str, age int deprecated, born int, email str  -- day 3
    persist user User

    fn main = {
      if user.born == 0 then user.born = year () - user.age  -- day 2: plain code, at each start
      -- ...
    }
    fn year -> int                                           -- declared here, defined elsewhere
    ```

    Day 2 could not have renamed `age` to `born`: that is another field,
    and the start would end the cell. Day 3 needs no code: `email` reads
    `""` from what day 2 wrote.

    ```mermaid
    flowchart TD
      E["a root's entry#59; its schema and its value"] --> Q{"the entry's schema against the program's type, record by record"}
      Q -- "equal" --> S["read as it is"]
      Q -- "the program's has more at an end" --> O["read#59; the new fields are their zero values"]
      Q -- "the entry's has more at an end" --> N["read#59; the fields the program does not know are kept, and commit writes them back"]
      Q -- "anything else" --> X["the cell ends and the entry is left as it was#59; a development start reads the zero value and logs it"]
    ```

    - **A value from before.** A field the stored value lacks reads as
      its type's zero value, which every type that may persist has. A
      variant the stored value's enum lacks is never its tag.
    - **A value from after.** It comes from another of the person's
      machines, where a later program committed it, or it is this
      machine's own after the instance went back to an earlier root
      (docs/store.md, "The boot space"). The program reads the fields it
      knows. The others are kept beside the root, a slice's elements
      with it, and `commit` writes them back as they were: a commit
      writes a root whole and an entry merges whole, so a program that
      dropped them would drop them on every machine. One value it
      cannot hold: an enum's of a variant it does not know, which ends
      the cell at its start as any other difference does.
    - **What is compared** is the shape of the root's type at every
      depth: the names and the types of fields and of variants, in
      their order, and the count of an `arr n T` and a `buffer n T`. A
      type's own name is not in it, so renaming or moving a type changes
      nothing stored. Neither is `deprecated`, which is the source's
      alone: a deprecated field may be read and is never written, which
      the compiler refuses.
    - **Any other change**, a field removed, renamed, of another type,
      moved or put between two others, and the same of a variant, ends
      the cell at its start with a line that names the root and what
      differs, and leaves the entry as it was: a program never writes
      over a value it cannot read. Dropping the value is not the
      default, since of two machines running the two forms each would
      drop the other's.
    - **A development start.** Whoever starts a cell may say that data
      of another form it cannot read is dropped: the root is then its
      zero value, as at a first start, and the log says so, `<time>:
      <source>: warning: dropping incompatible data of type User for
      persist user (dev mode): <why>`. It is an option of the start and
      not of the source or the binary, so that no program is shipped
      with it. Built (A8c): the
      word `discard=<cell>` on `sv`'s line for a cell of a test run, the
      word `discard` after `garden load`'s or `garden start`'s others
      and `discard` in `garden_load` and `garden_start` for a load; the
      starter's `SYS_CELL_DISCARD` in `CELL_START`, which `sv` sets in
      the cell's boot info (cell/sys.h), and which a cell it spawns
      has as well, so that a program's named cells read past what its
      own start reads past (A8g). Under it a root whose entry or object
      is of another form the start cannot read is its zero value, or for
      an object a new,
      empty one beside the old: an entry or an object of version 1, an
      entry of the other kind, a change the rules refuse, a value holding
      a variant, a field or a link the program cannot hold (an object's
      bare link that a trim left on no value among them, which no form
      can), a slice, a later object, an object of another form not on
      this machine, and a limit only the two forms together overrun:
      the fields the program does not know past what an entry holds or
      a schema of 4,096 bytes, an object's rewrite past the slots or the
      root's run. The log has, before `main`, `2026-11-14T00:52:12Z:
      tests/userbad.g:12: warning: dropping incompatible data of type
      User for persist user (dev mode): user has age in its entry where
      the program has born`, the wall clock in UTC, the root's place in
      the tree, its type's name and why. The entry stays as it was until
      the root's next commit, which writes the program's own form; for a
      root that is an object, the new object is named by that commit,
      and one that no commit names goes with the cell. An object of the
      program's own form that is not on this machine, which no open
      through the table finds, is dropped the same way.
      Damage still ends the cell: a table that cannot be read, an entry
      or an object of a version or a kind no program writes, or whose
      bytes are not what its header or schema says, an object of the
      program's own form that is on this machine and does not open. The start drops data of
      another form and does not hide a broken one.
    - **Why the schema is in the entry.** The size and the hash an
      entry has today (A8a) cannot tell a type that gained a field from
      another type. A hash does not say that one shape begins another.
      A size does not either: `rec a int, b byte` and `rec a int, b
      byte, c byte` are both 16 bytes, `c` lying where the padding was.
      And a field appended to a record inside the root moves what lies
      behind that record: with `type A = rec a int, b B, c int` and
      `type B = rec x int, y int`, `c` is at 24, and at 32 once `B`
      gains `z`. So every entry holds its schema, and the start's read
      is one walk over the entry's schema and the program's, the same
      walk for a value from before and one from after. In memory the
      root is always of the program's own shape, static data as today,
      so a read or a write is still a load or a store. The schema is
      also what lets a program that is not the root's own show its
      value.
    - **A root that is an object** follows the same rules. It is read
      and written in place, at offsets the program has compiled in, and
      every change the rules allow moves its elements: a field appended
      to the element's type makes each element larger, and one appended
      to the root's record, which goes behind its other fixed-size
      fields and before the field that grows, moves where the elements
      begin. So a start that finds an object of an earlier shape
      rewrites it once: it copies the value into a new object in the
      program's shape, the copy a compaction makes ("Slices", below),
      and one commit makes the entry name the new object, so that a
      start that ends before that commit finds the old one whole; the
      console says what was converted and how long it took. The old
      object stays in the store until `sv` can delete an object, which
      no op of today's does. An object of a later shape
      ends the cell: it cannot be read in place, and a copy into the
      earlier shape would drop the fields the program does not know. An
      object is this Garden's alone, so that happens only when an
      instance goes back to an earlier program after a later one
      converted the object; `garden try` runs a root on a clone of the
      store. A development start makes a new, empty object. Built (A8c,
      objects): the object holds its schema after its header, the value
      at an offset after it (docs/store.md, "A persistent root's
      object"); a start whose entry's schema hash is the program's opens
      the object as A8b did, and one of another hash rewrites it before
      any root is mapped. The old object is mapped whole, its schema
      checked against its hash and the entry's and compared with the
      program's; the value is measured in the program's shape, a new
      object of as many blocks made and the value converted into it by
      the walk of `lib/schema.c`, which pairs a growing record's fixed
      fields by position and its growing fields with each other, so that
      fields appended before the growing one are read as the rules say;
      then the entry names the new object, committed with the start's
      other objects. The line is `persist chain: its object rewritten
      from an earlier form, 200000 elements, 6400024 bytes, in 63.7 ms`,
      and an object of a later form ends the cell, `persist chain: its
      object is of a later form than this program's`. A rewrite writes
      the whole new object before a commit, so one larger than `sv`'s
      share of uncommitted writes for a program ends the cell there.
      Measured (docs/measurements/lang-a8c-objects.md): 200,000 elements
      of `tests.chain`, which gained a field each and a field before
      them, 60 to 64 ms.
    - **Built (A8c, entries).** The schema is bytes, a node per type in
      pre-order with the names of fields and variants (docs/store.md, "A
      persistent root's schema"), which the compiler writes
      (`lang/shape.c`) and holds to C's layout by a static assertion per
      type and field. Every entry holds its root's schema, the entry's
      version 2; one of version 1 ends the cell, since nothing is
      released. An entry whose schema hash is the program's is read as
      A8a reads one. Any other is the one walk of `lib/schema.c`: its
      schema parsed under limits and compared with the program's, its
      value checked by its own schema, converted into the root and
      checked by the program's own check. A difference the rules do not
      allow ends the cell with a line that names the path and what
      differs, `persist user: user has age in its entry where the
      program has born`, `persist user: user.age is int in its entry and
      float in the program`; so does a value the program cannot hold,
      `persist s: s holds Rect, a variant this program does not know`,
      and a link it knows into a field it does not, `persist l: l.head
      links to w, a field this program does not know`. A variant's
      fields are compared as a record's, so a variant gains fields at
      its end too. An entry with fields or variants the program lacks
      is kept, while the cell runs, in a Memory object of the runtime's:
      the entry the next `commit` puts, of the union of the two schemas
      (at every rec and enum the longer list), the value converted into
      it; `commit` converts the root over it, so that the unknown fields
      are written back as they were. Where the program changed the
      value around them: the elements of a counted `buffer` keep their unknown
      fields by position and one past its length is zeroed, an enum or
      `opt` whose tag changed has its unknown fields zeroed, and a kept
      link the program's change left on no value ends the `commit`
      before it writes, `a field this program does not know links to
      what it changed: nothing committed`. A deprecated field is never
      written by its name nor given a value by a construction: an
      assignment to it or into it, a `ref` of it, an argument at a `ref`
      parameter, a `push` or `trim` of it and a construction that names
      it are refused at build (`E037`, section 5), and a record with one
      is constructed by name, the field left out and so its zero. A
      whole record assigned, pushed or copied carries its deprecated
      fields as they were, a constructed one zero: the rule keeps the
      program from setting the field, not from copying a value that
      holds it. Measured (docs/measurements/lang-a8c-schema.md):
      the read of an entry of the program's schema is A8a's, 32 ns warm;
      the walk of an earlier form's, 0.31 to 0.33 µs; of a later form's,
      its fields kept, 0.13 ms, almost all of it the Memory object's two
      hcalls.
    - **At build.** The compiler sees no store, so the start is where
      the rules are held. A check at build, of a root's type against
      the forms it had in earlier commits of the source graph
      (docs/source.md), is not designed (section 8).
  - **A root's name does not change.** Its key is its name, so a root
    renamed, or moved to another namespace of its program, is another
    root: it starts as its zero value, and what was kept under the old
    name stays there. It is the rule a field has ("A type that
    changed", above), and nothing follows a root from one name to
    another.
  - **A namespace the starter gives (A8e).** `persist palette Palette in
    shared;` is a root in a namespace that is not the cell's own.
    `shared` is the program's name for it, as a parameter's name is,
    and whoever starts the cell binds it to a handle of a namespace it
    holds. A start that leaves one unbound is refused with a message
    that names the program and the namespace, `chess needs shared`. No
    name written in a program is authority over another cell's state.
    A namespace is a key-value table of its own, so a handle of one is
    a capability to that table.
    - **One writer.** A namespace has one writer, as every object has
      (docs/mailbox.md 5): its handle with WRITE moves, and a clone
      reads and never writes. Cells that all change one state do it as
      the language has it elsewhere (section 4): one holds the
      namespace and the others send to it on a channel. On another
      machine the table is that machine's copy with a writer of its
      own, and the replicator merges the two by record
      (docs/concurrency.md 5.1), as it does a cell's own table.
    - **Read or written.** The compiler knows which namespaces a
      program commits a root in, so the binary's list says of each
      whether the program reads it or writes it, and a start that
      binds a clone where the program writes is refused as an unbound
      one is, `chess writes shared`.
    - **What a reader sees.** A cell reads a namespace it was given as
      it was committed when the cell started. What the writer commits
      after that the cell finds at its next start; nothing tells a
      running reader, until a program needs it.
    - **The binding is made at a `spawn`** (section 4), the first
      start that binds one, a clone of a namespace the spawner holds.
  - **A field that owns another object (A8f).** `obj T` in a persistent
    type holds another object's id and owns that object: it moves and is
    never copied, as a handle, so an object has one owner, and
    overwriting the field deletes the object with the commit. Opening
    it gives a handle, and references into the object are `ref`s rooted
    in that handle, as a view is rooted in a Memory handle. The open is
    where a cell waits while an object is brought to this machine,
    whole: what is open is on the local drive, and no access after the
    open waits on another machine. This
    is the form a reference from one root to another takes; the words
    that make and open one are A8f's to settle.
  - **Three rules** that static roots make compile-time checks rather
    than the debug-build commit scan docs/project.md plans: a value
    stored into a persistent place may hold no `ref` rooted in the
    volatile half; links inside persistent data are `link`, offsets
    within the object, which is M2's rule for persistent memory, so an
    object is self-contained bytes that replicate between devices as
    docs/concurrency.md wants ("addressed by id, not by location"); and
    no function values exist in data at all, which is the language's
    structure, not a rule.
- **Messages are flat.** `send` takes a value with no `ref` or `view` at
  any depth (links inside it are fine, since the value is contiguous),
  variable-size values included (section 4 says where the copy goes), and
  `decode T` verifies the bytes before they become a value: framing, every
  tag, every length, every link, by a function the compiler generates per
  message type, which a `recv` from `sv` runs on every message too. What
  is verified is a copy no other cell writes, so that the cell that holds
  a mapped object with WRITE cannot change a tag between the check and
  the value. A link passes when it lands where the value's own layout has
  a value of the link's type that the check reads as one: the value
  itself, a field of a `rec`, an element of a counted `arr`, an element of a
  counted `buffer` below its length, or the value of an `opt` that has one, at
  C's offsets; in an `arr` message the same, in the element the link
  lands in. A link into the middle of one of them, past a counted buffer's length
  or into an enum's variant makes the message malformed, the variant
  even when the tag names it, since its bytes are another variant's once
  the tag changes and no program makes such a link (an arm binds a
  copy); and so does a bare `link` of 0, which is no value. A link read
  from a message is so a value the check read, its own links included,
  and is aligned for its type, since the runtime copies every message to
  a place aligned for its type. A value of a type that crosses cells
  (below) and holds a link is checked the same where it leaves its cell,
  as `commit` checks a root: by `send` and a `select`'s send case, on
  every channel, between coroutines too, by `spawn` for an argument, by
  `encode` and by `store`; a `select` checks every send case's value it
  evaluates, whichever case runs. A link the program left on what is no
  value now, an element past a counted buffer's length or the value of an `opt`
  that became `None`, ends the cell with a line that names the statement
  (`main:10 send: a link in the value lands on no value of its type`),
  since the reader would drop the value as malformed and the sender
  would never hear of it. A value of a type that stays in its cell,
  variable-size or holding a `task` or a capability of no known kind,
  sent between coroutines, is not checked, since no check reads it. The
  check costs 1.63 to 1.74 ns a link, so that the 65,000 of the largest
  root come to about 0.11 ms, about 1% of its `commit`
  (docs/measurements/lang-link-check.md).
  `encode v` is a flat value's bytes as an `arr byte`, the inverse, and
  `store` and `load` the typed accesses into bytes a program shares
  through a mapped object (section 2's table): a value is its own
  serialized form, so a C peer's struct is a `rec` of the same layout. A
  C protocol that a program in the language receives capabilities by
  lays them out as the language does, a slot of an `opt` per capability,
  its tag set when the message carries it (`struct sys_cap_slot` in
  `cell/sys.h`): the boot message, a slot per kind of capability and a
  `CLIENT`'s Channel as a SEND and a RECV handle, an `opt wchan` and an
  `opt rchan`; a client's message to the compositor (`cell/scene.h`); a
  note of the `gpu` cell's (`cell/gpu.h`). A
  message type may contain handles: a `wchan`, an `rchan`, a `cap Memory`,
  a `cap Display`, a `cap Input` or a `cell`. The compiler emits a descriptor per message type, the
  offset and kind of each, with the offsets the C compiler's
  (`lang/cmsg.c`), and the runtime moves a message's capabilities by it:
  on the way out each handle field gives the capability that goes, in
  the descriptor's order, up to `SYS_MSG_CAPS` of them (docs/mailbox.md
  5), and the payload goes with those fields zeroed; on the way in the
  bytes are verified, the capabilities counted against the descriptor,
  and each becomes its field's handle. A type crosses cells when it is
  fixed-size, or an `arr` of fixed-size elements with no handle, whose
  elements alone are the payload and whose length is the message's size,
  so that a C peer's payload is an `arr byte`; a `task` and a capability
  of no known kind (`cap Any`, `cap Channel`) stay in their cell; any
  other variable-size value across cells waits for the program that
  sends one (`E029`), a fixed-size record with slices being the first
  decided ("Slices", below), and a message is at most `SYS_MSG_MAX` bytes
  until `move` lands. A channel's handle crosses when the channel's
  values do.
  The kind and rights of a capability that arrives are the sender's
  word, since no op says them: a wrong one reads as a closed channel
  where it is used and never ends the cell there.
- **Hot reload is free.** State is the persistent stacks, code is the
  binary, and no code pointer can exist in state. A root's schema is
  kept with its data, and a hash of it in the binary; there is no version
  number. Built (A8c, entries): the schema itself in every entry and in
  the binary, its hash beside it, and a new binary that reads what an
  earlier one wrote, and an earlier binary what a new one wrote, by the
  rules of "A type that changed" above; an object of an earlier form is
  rewritten once at a start. There is no `migrate`: a type
  that only gained fields needs no code, a change of what the data
  means is plain code in `main`, and any other change of a root's type
  ends the cell at its start.
- **One vCPU, no threads.** Concurrency inside a cell is coroutines and
  across cells is actors; section 4.
- **What the compiler settles (lang_plan.md A3).** The rules
  above held on every example; these are the choices made where they
  left room, each marked `Decision:` in `lang/stacks.c` and
  `lang/roots.c`. A value is fixed-size, sized (`arr T`, `packed`, anything
  holding one: sized at construction, then frozen) or growable (`buffer T`,
  anything holding one); a `rec` holds at most one growable part, no
  element of a `buffer` or an `arr` grows, and a counted `buffer`'s element is
  fixed-size. Every variable-size local, parameter copied in and
  temporary has a data stack of its own while it is live, the sized ones
  too, so that any of them can be assigned a new value of another size
  by resetting its stack; two growable locals live at once are two
  stacks, never a refusal. A value written where it goes while its
  value is evaluated, a binding of `let`, a construction, a `Some` or a
  call's result or copy, is live from before that value: its stack is
  taken first, so that no binding of a block inside the value lies
  there. A function's variable-size result is left on
  a stack of the callee and the caller copies it into its binding, which
  is what `let` does with a value; building it in the caller's stack in
  place is an optimization to measure. An instance's stacks are
  numbered from its base, every callee's base is above everything its
  callers hold at once, and the count is the highest base plus need; a
  fixed-size global is static data and a variable-size one a stack of
  its own; a persistent root takes no stack: a fixed-size one is static
  data, any other its object in the high half ("Persistent roots",
  above). Roots are ranked by lifetime: a
  reference may be bound or stored only where its root lives at least as
  long, returned only when rooted in a `ref` or `view` parameter, static
  data or a definition, and a `var` reference keeps the root it was
  bound with. A value that holds references is a root of its own; a
  reference read out of a container is rooted in the container, which
  bounds how long it lives and not what it reaches (section 2). A
  record's `in` field does not count among them: its view is rooted in
  the record's own handle (section 2, "Binding and references"), so it
  bounds nothing. A value
  that holds links is read and written in place. Its links point into
  its root's own value, the only place a link is stored, and a value is
  contiguous, so a copy of the whole keeps them; a part of it, a field,
  an element or a variant's field, may link outside itself, and nothing
  relocates a link, so a copy of a part points nowhere. A part that
  holds links is not stored, pushed, sent, put in a construction or
  returned (`pool[] is a copy of Node, which holds links`), so a call's
  result that holds links is a whole value. A copy of a place or a part,
  by `let`, `for`, an arm or a parameter, a block's too, the copy an
  `if`, a `match` or a block makes of a part it yields, and `copy`
  through any reference but one straight to a whole local binding of the
  function's, a parameter's, a view's, a `var` reference's, a global's,
  a call's result or one of either of two roots, is pinned: its
  links are not read, it is not stored, pushed, sent or returned, and no
  reference to it is given to a parameter, whose callee would read them.
  A part's links are its own whatever they lie under, a `buffer`'s or an
  `arr`'s elements too, and a parameter whose type holds links only
  there is not pinned, so such a part is refused where it is passed. A
  part of a pinned value is pinned when it holds links, and so is a
  reference or a view that reaches one: one an arm binds, one `push`
  returns, one a `var` reference is retargeted to. Of two results, each
  name a `let` binds takes its own result's pin. A persistent root's type
  holds no `ref` or `view`, so the only reference into it is a `link`
  rooted in it. A message's capabilities lie at fixed offsets, in a
  `rec` or a counted `arr` and before any variable-size field, never inside a
  variant, an `arr` without a count, a `buffer` or a `packed`; the layout is C's with
  natural alignment, an enum a byte tag then its largest variant, a
  handle 8 bytes, a `link` a 4-byte offset with 0 for `None`, a `view`
  16 bytes.
- **What the emitter settled (lang_plan.md A5),** each marked
  `Decision:` in `lang/stacks.c`, `lang/cstack.c` and `lang/cexpr.c`.
  Every element of an `arr` or a `buffer` is fixed-size and a
  variable-size field is its record's or variant's last, so that every
  field and element is at a constant offset and the one growable part
  grows at the end. The tops are kept nowhere: with one value per stack,
  at its base, a stack's top is the end of its value, computed from the
  value's length when `push` or `trim` needs it, so a scope's exit stores
  nothing. An `arr` or `buffer` without a count is laid out as its length then its elements;
  a `packed` value is the enum's layout cut at the end of the live
  variant. A construction that is pushed or assigned is built in place,
  with its fixed-size field values read into temporaries before its
  place is taken and the first store made (section 2, "The order of
  evaluation"), since a link in it is an offset from the field's final
  address and the value may be assigned over the place it reads from;
  one assigned over a global holding handles is built aside and copied,
  and takes no link into the global (the same section). A
  variable-size `opt` or `packed` value is built only where it goes (a
  binding, a field, a pushed element, an assignment); converting a value
  to one in a value position, such as an argument, needs a binding first
  (`E026`). A variable-size argument is a pointer to the caller's value,
  copied onto the parameter's own stack at entry; a variable-size result
  is a pointer to the value on the callee's stack, copied by the caller.
  Every index is still checked: the check costs a tenth of a nanosecond
  per element (docs/measurements/lang-a5-growable-values.md).
- **Zero values (lang_plan.md A6d).** A named construction
  gives the fields it does not name their type's zero value, which is the
  type's all-zero bytes when those are a value of the type, marked
  `Decision:` in `lang/const.c` and `lang/cexpr.c`:

  | type | zero value |
  |---|---|
  | the integer types and `byte` | 0 |
  | `float`, `f32` | 0.0 |
  | `bool` | `false` |
  | `opt T`, `opt link T` | `None`, whatever `T` |
  | `arr T`, `buffer T`, `buffer n T` | the empty value |
  | `arr n T` | `n` zeros of `T`, when `T` has one |
  | `rec` | every field's zero, when every field has one |
  | `enum`, `packed` | the first variant with its fields' zeros, when they have them (`Idle`, or `Circle { 0 }`) |
  | `prog T` | 32 zero bytes, a hash that names no program |
  | `ref`, `view`, a bare `link`, a handle (`wchan`, `rchan`, `task`, `cell`, `cap`), anything holding one | none: the field must be named |

  A bare `link T` has no zero since 0 is no offset to a value and the type
  has no `None`. The empty value `arr n T` is the zero value, refused
  (`E009`) where `T` has none. `arr T` has a zero value, the empty array
  a field of the type is given, and no empty value to write: an `arr`
  without a count is sized where it is made, so `arr T` written as a
  value is refused (`E008`). In the emitted C each omitted field is zeroed by itself,
  a fixed-size one by a `memset` of the field and a variable-size one by
  its empty value, after the named fields' values are read into
  temporaries and before they are stored, so that a construction assigned
  over the place it reads from (`x = Item { s = x.s }`) keeps the
  write-before-read guarantee above and a named field built in place is
  never cleared before it is read.
- **Slices (lang_plan.md A12, built; A12b and A12c not).** `slice T` is
  a read-only array, and `str` is `slice byte`. It is what a record that
  persists holds a string in: a counted `buffer`'s capacity is part of its type,
  and a stored root's type does not change under its data, so a string
  in a counted `buffer` can never be given more room. A12 built the
  type, its borrows and literals, and a slice as a field of a value on
  a data stack; a slice in a persistent root (A12b) and in a message
  (A12c) are refused until those steps (`E024`), as is any other value
  that holds one (below).

  ```mermaid
  flowchart LR
    subgraph cell["a value in the cell"]
      R["the record#59; each slice 16 bytes"] -- "a long slice: a length, and an offset from the field" --> E["elements, written once#59; a replaced slice's stay, dead"]
    end
    cell -- "commit of an entry, send, any copy#59; the record and the live elements" --> P["an entry, a message, the copy#59; no dead elements"]
    P -- "the start's read, decode#59; every length and offset checked" --> cell
  ```

  - **The form.** A slice is 16 bytes wherever it is, so a record with
    slices is fixed-size: its fields lie at constant offsets, it holds
    as many slices as it likes, and it may be an element. Elements that
    fit 15 bytes are in the 16. Sixteen zero bytes are the empty slice,
    which is the type's zero value, so a `str` field added at a
    record's end reads `""` from data written before it. More elements
    are a length and an offset from the field itself, as a `link`'s is,
    to elements in the value that holds the field, so that the value is
    self-contained bytes that may be mapped anywhere and carried to
    another machine. With `type User = rec name str, age int, email
    str;`, 40 bytes:

    | offset | field | holds |
    |---|---|---|
    | 0 | `name` | `Ada`: 3 bytes, in the 16 |
    | 16 | `age` | 36 |
    | 24 | `email` | the length 25, and the offset 16, to byte 40 |
    | 40 | | `ada@a-long-domain.example`, written once |

    The 16 bytes' last is the head (lang/emit.c, `slice_decl`): below 16
    the short form, that many elements in the bytes before it and the
    rest zero, so that they begin at the slice's own address, aligned as
    a field of 8 bytes is; `0x40` the long form a holder keeps, its
    first 8 bytes the offset from the slice to its elements; `0x80` a
    borrow's, the elements' address; `0xC0` kept free for an array named
    by its hash (below). A long form's other 7 bytes are its count.
  - **Where the elements are.** With the value that holds the slice:
    behind it when its size is fixed, a record or an `arr n T` of them,
    and in a second part of its region when it grows, a `buffer` of
    records, whose own elements stay contiguous. Built for a value on a
    data stack: such a holder lies 8 bytes past its stack's base, and
    those 8 bytes are the top of its elements, past the value for a
    record or an `arr n T`, from the stack's second GiB for a buffer,
    whose records fill the first and whose `push` past it ends the cell
    (`buffer past half its stack`). A holder inside another, a field or
    an element, writes behind the outermost one's top, which the stack
    its address is in finds. A global that holds one is on a stack of
    its own, as a variable-size global is. An `opt`, an enum, a `packed`,
    an `arr T` and a counted `buffer` that hold a slice, and a record
    that holds one and a variable-size field, wait for a program that
    needs one (`E026`).
  - **Assignment and copies.** Assigning to a slice field copies the new
    elements in behind those already there and leaves the old ones
    dead. Nothing is written over, which is what keeps a borrow taken
    earlier reading what it read. A copy of the holding value, by `let`,
    `push`, an assignment, an argument, a result, a `go`'s argument, and
    with A12c and A12b a `send` or the `commit` of an entry, writes the
    record and the live elements alone, so a copy holds no dead ones,
    and it is never pinned as a copy of a value that holds links is. A
    whole new value assigned to a record or an `arr n T` that holds
    slices goes behind the old one's elements too, so it shrinks nothing
    and a borrow of the old value stays live; a whole new buffer is a
    new buffer, which shrinks it (`E022`), as `trim` does.
  - **A local or a parameter** of the type is a borrow: the same 16
    bytes, the long form an address into its root, rooted as a `view`
    is and never written through, so passing one copies nothing. An
    `arr`, a `buffer` or a `view` is borrowed as a slice where one is
    expected, a range of a slice is a slice, a short one's elements
    copied so that no borrow points into a local's 16 bytes, and `copy
    s` is an `arr` of the slice's elements, for a program that wants to
    write them; a slice where an `arr` is wanted is refused (`E008`), and
    so a literal given to an `arr byte` is `copy "..."`. A field or an
    element read is borrowed, its root the holder's. A string literal is
    a `str` in static read-only data, and binding it copies nothing and
    takes no data stack; a constant of one is a `str`, `const NAME str =
    "..."`. `write`, `sendraw`, `sha256`, `decode`, `load`, `panic` and the
    prelude's printers take a `str`; `store`, which writes, a `view`.

```
type User = rec name str, age int, email str

fn name u ref User -> str = u.name     -- a borrow of the field, rooted where u is

fn main = {
  var users = buffer User
  push users User { name = "Ada", age = 36, email = "ada@a-long-domain.example" }
  let before = name users[0]
  users[0].name = "Ada Lovelace, past fifteen"  -- behind the buffer's top; "Ada" stays
  let kept = users                              -- the records and their live strings
  print before " " kept[0].name " " kept[0].email "\n"
}
```

`before` reads `Ada` after the field was written again, and `kept`
holds the new name and the email, and not the old name, which it never
copied.
  - **Elements** are of a fixed-size type that holds no slice, and no
    reference, handle or link, since a holder keeps them as bytes
    (`E025`; a sized element `E026`). A slice of slices, `slice str` for
    a note's tags, follows when a program needs one; the form does not
    rule it out.
  - **In a persistent root** a slice counts as its 16 bytes when the
    compiler decides whether the root's type is fixed-size, so `persist
    user User;` is an entry of the table and merges between a person's
    machines as every entry does, whole; two roots merge apart. The
    entry holds the record and its live elements, 1,048,495 bytes
    together at most. The record's part is known when the program is
    compiled (`E033`); the elements' is not, and a `commit` of a larger
    value ends the cell before it writes anything, with a line that
    names the root and the size, as a store with no room does. In the
    cell such a root keeps its dead elements until the next start. A
    root that is an object is written in place, so a replaced slice's
    elements stay in it on the drive: the object's header counts them,
    and nothing compacts them until a program shows the need, when a
    start, where no borrow points into the object yet, compacts one
    whose dead elements outweigh its live ones.
  - **In a message** a fixed-size record with slices crosses cells in
    the entry's form, the record and then its live elements, within
    `SYS_MSG_MAX` together; `decode` checks every length and offset
    against the message, and the received value's slices borrow the
    message's bytes.
  - **Large arrays.** An array past a threshold is to be kept outside
    its entry under the hash of its bytes, the entry holding its length
    and the hash: elements written once cannot change under their hash
    or conflict between machines, and the record's other fields then
    change without the array being written or sent again, where an
    entry is written and sent whole. That is a blob, which is not
    designed ([docs/blobs.md](blobs.md)). Until it is, the entry's limit
    stands, and large bytes are a root of their own that is an object,
    `persist photo buffer byte` today, on one machine.
  - **Left out:** a `buffer` inside an element, which needs free lists
    or a collector that moves what it keeps, a heap. A root's own
    `buffer`, `link`s between its elements and `obj T` (A8f) serve
    those cases. And `slice n T`, and an `==` of two slices, which is
    refused (`E008 == on str`), until a program needs one.

## 4) Concurrency: coroutines in a cell, actors across cells

A cell is an actor: one vCPU, its own memory, messages in and out through
Channels. Inside a cell, concurrency is coroutines: cooperative,
single-threaded, scheduled by the runtime on the completion queue. There
are no threads, locks or atomics, and no data races: nothing runs at the
same time inside a cell, and nothing is shared between cells except a
Memory object passed by capability. `tests.fetch` is the first half of
this example in one cell, and `tests.actors` the second across cells.

```
fn main = {
  let a = go fetch 1                    -- start a coroutine; a is a task arr byte
  let b = go fetch 2
  let x, y = await a, b                 -- suspend until both are done; x and y are opt arr byte
  -- ...
}

fn fetch id int -> arr byte = {          -- suspends inside; the signature does not say so
  let src = open id                     -- a call that suspends is written as a call
  try recv src                          -- the document lands on fetch's own stack (section 3)
}
fn open id int -> rchan arr byte        -- declared here, defined elsewhere (tests.fetch has one)

fn actors = {
  let jobs, work = channel int          -- unbuffered, a wchan int and an rchan int: a send completes when a recv takes it
  let done, results = channel int 16    -- buffered: a send completes while there is room
  let w = try spawn worker (clone work) (clone done)  -- a new cell from this binary; a second holder is a clone
  let w2 = try spawn worker work done   -- the last holders move into the second worker
  try send jobs 3                       -- try: panic if no receiver is left
  let r = try recv results              -- try: panic if no value is there and no sender is left
  assert r == 30
  drop jobs                             -- the last wchan int: both workers' loops end
}                                       -- results, w2 and w drop here, newest first: a running cell ends

fn worker work rchan int, done wchan int = {
  for v in work { try send done (v * 10) }   -- each value once, until the last wchan int is dropped
}
```

- **Coroutines.** `go f args` starts `f` as a coroutine and returns a
  `task T`; `await t` suspends until it finishes and yields its result as
  `opt T` (`bool` for a task of no value), and `await a, b` waits for
  several, one after the other. A function that contains a suspension
  point, or calls one that does, is a coroutine; nothing in its signature
  says so, and `check` reports it (section 5). Called directly, a
  coroutine runs to completion inside its caller, as its state machine
  inlined there; `go` is what makes it concurrent, and `go` of a function
  that never suspends is allowed: it runs whole when its turn comes. A
  task is awaited once; a second `await` of it is `None`.
- **Suspension points are words.** Only `await`, `recv`, `send`,
  `spawn`, a `select` without `default`, `for` over a channel and calls
  to functions that contain them suspend. Everything else runs to completion, so a
  reader sees every point where another coroutine may have run in
  between, and may have shrunk a global (section 2, "Binding and
  references"), which no binding of the function that shrinks it shows.
  So in a program that starts a coroutine a reference into a global that
  can shrink is not held across a suspension point, by a binding live
  there, an argument of the call that suspends or one evaluated before
  it in the same form (`E022`, `gxs under r across a suspension point`,
  `gxs under a reference into it held elsewhere across a suspension
  point`), nor is it a coroutine's result, which its `await` gives
  rooted nowhere (`gxs -> the coroutine's result`), nor given to `go`,
  whose coroutine holds
  it from its start (`E021`, `gxs -> the coroutine`): it is taken again
  after the suspension point. A program that starts none runs nothing
  beside `main` while `main` waits. `sleep` is the one word of this list without a runtime: `sv`
  has no timer op, so `sleep` is refused (`E035`) until it has one.
- **Frames are fixed-size values; stacks are the coroutine's.** A
  coroutine started by `go` compiles to a state machine over a frame that
  holds its fixed-size parameters, result and variables and the base of
  its data stacks, so that a resume is a jump into the body past no
  declaration it reads after. Its variable-size values live on stacks
  that are its own for its lifetime (section 3), so they may live across
  a suspension point like any other; `go` copies a variable-size argument
  onto the coroutine's stacks as a call copies one onto a parameter's,
  and `await` copies a variable-size result into the awaiter's binding
  before the stacks go back.
  The frames of every coroutine in a program form one enum the compiler
  generates, held in a table of fixed-size slots each the size of its
  largest variant, so that any slot holds any coroutine; there are no
  function pointers anywhere, and the scheduler dispatches on the tag.
  The table has 128 slots and a program's channels 64 headers and 64 KiB
  of buffers, named constants since the program cannot say how many it
  makes at once; running out ends the cell with a message.
- **Handles are single-owner.** `wchan T`, `rchan T`, `task T`, `cell` and a
  writable `cap Memory` are handles: what a holder has is a right, as in
  `sv`'s capabilities, and the count of holders is what the runtime acts
  on. Binding a handle to a second name, passing it as an argument,
  starting a coroutine or a cell with it, storing it or sending it moves
  it, and the name it came from is dead (`E027 Moved`); `clone h` makes
  another holder with the same right, so a second holder is always
  visible in the text. A handle still held at its binding's scope exit
  drops, newest binding first, and `drop h` drops it early. The rule is
  what lets `channel` give two handles and a channel close by count
  rather than by a `close` word. What the compiler settles
  (lang_plan.md A6b, each marked `Decision:` in `lang/roots.c` and
  `lang/emit.c`): a value that holds a handle is a handle for these
  rules, and the handle inside it moves with the whole value, never on
  its own, but for one kind of part, a **take**: an `opt` field or element
  of a `var`, or of what a reference reaches, at any depth, which is to
  say a part an assignment may write, gives its value up to a move, a binding, an argument, a send, `if let` or
  `match`, and is `None` after, the rest staying the binding's. So an `arr`
  or a `buffer` of `opt` handles is a table of them, found by index and put
  back with an assignment, `txs[k] = Some t`, which drops what the part
  held; and a record received into a `var` hands out the handles in its
  slots (`lang/test/build_take.g`). Any other field or element, an `opt`
  part of a `let` or a parameter reached through its own name, a global, `copy` of a value holding a
  handle and `for` over elements holding one are refused (clone the
  handle, or use it in place: `send r.reply v` is a use, as `recv`,
  `await`, `map` and the cases of `select` are); a value holding
  handles drops each of them when its binding goes, a received value's
  with the receiver's binding, a buffered value's when the channel's
  last `rchan` drops, and a finished
  task's result's when the task is dropped unawaited; a binding of a
  loop's outside may not move inside the loop, since the next iteration
  would find it dead, nor one of a block's outside inside the block, by a
  statement or as its result, since its callee may call it again, and a
  move in one branch of an `if`, `match` or
  `select` is a move after it; a value holding a handle cannot be
  discarded in statement position (`E013`), as a `bool` or `opt` cannot,
  nor used where nothing takes it while no binding holds it, since only a
  binding drops: a part read out of a call's result, a construction or a
  block's value, a capability mapped or cloned, a channel sent or
  received on and a task awaited that are no binding's are `E013`, `Both,
  which no binding holds: bind it first`; an `if`, a `match`, a
  `select` or a block whose storage is followed (section 2, "Binding and
  references": growable, or holding a Memory capability) and whose every
  branch yields a binding or a global outside it lends the one that ran,
  which keeps its value and drops it, so `map (if c then a else b).m`
  moves neither, where a `match` takes its scrutinee's handles as a `let`
  of it would: of a choice, the value of the branch that ran, every
  branch's binding moved after it, and the binding `Some` wraps;
  `clone` takes a `wchan` or an `rchan`, or a `cap Memory`, whose clone
  reads and never writes, since write rights to an object are exclusive
  (`CAP_CLONE`, docs/mailbox.md 5); a `task` has one awaiter (the first
  `await` frees its frame) and a `cell` one owner; `drop` takes a binding
  by name; a binding that holds a Memory capability and moves takes the
  references rooted in it along, as its drop does (`E022`), so the view
  of a mapped Memory capability does not outlive the move, a function's
  result and `sendraw`'s gift excepted, where the mapping stays good, and
  a construction that moves it into the field a record's `in` field
  names, where its view goes into the record with it (section 2). The emitted C keeps a flag
  per binding that a move sets, so a scope's exit drops what is still
  held with explicit decrements: there are no destructors, and a value
  holding handles drops through a function generated for its type.
- **Structured.** A task is a handle: it drops at its binding's scope
  exit, when a `var` holding it is assigned over, or by `drop`, and
  dropping it cancels its coroutine; a `cell` handle dropped ends its
  cell. Cancellation is a value: in a canceled coroutine `recv`,
  `send` and `await` complete at once when they can and otherwise return
  `None`, `false` and `None`, never waiting again, so the coroutine
  returns like any other; its own tasks drop as it returns, and a
  coroutine it starts is born canceled. A `select` is not interrupted,
  since it has no `None` to return. There are no asynchronous exceptions.
  A canceled coroutine still runs to its return, and nothing where it
  was started bounds when that is, so a coroutine borrows nothing: an
  argument of `go` that holds a reference rooted in a binding, a
  parameter or a temporary, a place given to a `ref` parameter among
  them, is `E021` (`m -> the coroutine`), and so is a block, which reads
  the frame of the function that wrote it (`a block -> the coroutine`).
  A coroutine is given what it reads as a value, a copy or a handle
  moved or cloned in, which it maps itself; and a function's result
  keeps what the function mapped, since nothing it started holds it.
  A task passed on, returned or stored moves, as every handle does, and
  its coroutine is canceled where the new holder's scope ends.
- **Failure is explicit.** `recv rx` is `opt T`; `send tx v` is `bool`,
  false when the channel is closed, that is, when no receiver is left,
  and across cells also when the value cannot go there now (below). A `bool` or `opt` result cannot be
  discarded: `try e` panics on `false` or `None`, `if let` and `match`
  handle it, `let` keeps it. `send tx v` and `await t` alone are
  compile errors; `try send` on a closed channel ends the cell with
  `send on a closed channel`. `memcreate` and `map` are `opt` for the
  same reason: what `sv` has room for is not the program's alone to
  decide (section 2, "The ABI, generated"). A value holding a handle that a `send`
  could not deliver, since no receiver was left, drops its handles.
- **Channels are Go's, with values copied and two handles.** `channel T`
  makes one unbuffered channel and gives its two handles, `let tx, rx =
  channel T;`, a `wchan T` that sends and an `rchan T` that receives;
  `channel T n` makes one with a buffer of `n`, a literal. A `send` on an
  unbuffered channel completes when a `recv` takes the value, on a
  buffered one when there is room; a `recv` completes when a value is
  there. Each value is received exactly once, in the order one sender
  sent it. A channel closes by count: when its last `wchan` drops, `recv`
  drains what was buffered and then returns `None`; when its last `rchan`
  drops, `send` returns `false` (`try send` panics, which is Go's
  behavior for a closed channel); `drop tx` is the early close, and there
  is no `close` word. `for v in rx { }` receives until the channel is
  closed. `select { recv a v => e; send b x => e; default => e; }` runs
  the first case that is ready, in source order, so it is deterministic;
  without `default` it suspends until one is; a closed channel makes no
  case ready, since there is no zero value for `v`, where Go's would
  yield one. The one difference from Go: a value is copied on send, never
  shared, so it must be flat (section 3); it may carry a capability, and
  it may be of any size. At a rendezvous the copy goes straight into the
  receiver's binding, which lives on the receiving coroutine's own stacks
  (section 3); a buffered channel of a variable-size `T` keeps its values
  in a byte queue with their lengths, first in first out, the one place a
  `buffer` of variable-size elements exists, with 1 KiB of room per value of
  its count (Decision, `lang/co.h`), and a value that does not fit the
  channel's bytes waits as if there were no room. A value sent is built
  on a stack of the sender's and copied from there, so it stays put
  while the sender waits. `send tx (move xs)`
  is the form that hands `xs` over instead of copying it: inside a cell
  the runtime moves the value's stack pages to the receiver's stack, no
  bytes copied, and across cells `sv` moves the pages; it is for later,
  with the app that needs it (`move` is no word yet, so it is an
  unresolved name, `E007`), and the compiler may turn a copy into a
  move when `xs` is dead after the send, which changes nothing a program
  can see. `recv` verifies a message before it is a value; a malformed
  one is dropped and counted, never a panic, since a peer must not be
  able to end this cell. A channel whose handles were never cloned has
  one sender and one receiver, which the compiler can see; a simpler
  queue for that case is an optimization to measure, not a semantics.
- **One kind of channel, in a cell and across cells.** A channel is the
  cell's own, a record of its runtime, until one of its handles leaves
  the cell, as a field of a message on a channel that crosses already or
  as an argument of `spawn`. Then it becomes a Channel of `sv`
  (docs/mailbox.md): `CHANNEL_CREATE` with the buffer's count as the
  depth, what it buffered and what its parked senders hold sent into it
  in order, and from then on its sends, receives, closes and counts are
  `sv`'s, for every holder in the cell, since a handle is the record.
  The semantics are the same: a send completes at once or parks until
  `sv` says `TAKEN`, a `recv` parks until a message comes, the last
  `wchan` anywhere closes it for receivers after the queue is drained and
  the last `rchan` anywhere makes a send false. The cell is one holder to
  `sv` of each side, whatever the count of its handles: `clone` and
  `drop` count in the record, a side's last handle drops the capability,
  and a handle that leaves is a `CAP_CLONE` of it, or the capability
  itself when it is the side's last in the cell. `endpoint T`, the
  cell's boot channel typed, is such a record from its first use,
  made of the one capability `sv` gave the cell: a `wchan T` to the peer
  and an `rchan T` from it, whose drops reach nothing, since the Channel
  is the cell's for its life; a C peer's messages are an `arr byte`,
  decoded per kind after the leading word is read (`tests.clicker`).
  What is different across cells, each marked `Decision:` in
  `lang/crtsv.c`: a value is taken when the receiving cell has it, not
  when a coroutine reads it (docs/mailbox.md decision 4). The runtime
  asks `sv` for one message per coroutine parked in `recv`, so that is a
  rendezvous but for two cases: a cell is given whatever was sent
  between the moment a capability with RECV entered its table and its
  first instruction about it, and a `select` that fired on another case,
  or a canceled receiver, leaves its request behind. Such a value waits
  in the record for the next `recv`; a cell that ends, drops its last
  `rchan` or passes it on without receiving it has lost it, and the
  sender was told it was taken. A send that `sv` holds pending cannot be
  taken back, so a sender canceled while it waits may still be received.
  A channel that crosses buffers at most `SYS_CHANNEL_DEPTH` values, 16,
  and its queue holds 16 messages in all, buffered and pending: one more
  `send` is false, since `sv` has no event for room (docs/mailbox.md
  decision 14) and the depth and fill of a channel that arrived are its
  maker's choice; so is a send whose value holds a handle `sv` will not
  carry there, a handle of that very channel, and an empty `arr` to a
  port's end, which takes no empty message. Nothing the other side of
  a channel can bring about ends a cell in a `send`: it is false, and a
  failed `try` says which it was (`send on a channel across cells whose
  queue is full`). A `select` tries a send to another cell when it is
  evaluated, with `SYS_MSG_NOW`, and does not wait for it: it parks on
  its other cases, and with `default` it is the send that does not wait;
  a cell left asleep in such a `select` is reported with the case named
  (`select on channel 1 (a send to another cell, which a select does not
  wait for)`).
  A `select` with `default` and a `recv` case polls a channel across
  cells: it reads the completion queue and leaves a request with `sv`
  when none is out, and rings the channel's request when it was not yet
  rung, so that a message `sv` holds for the channel is the poll's.
  Otherwise the scheduler reads the
  completion queue when no coroutine is ready, so a cell whose
  coroutines never all suspend, and never poll, hears nothing from other
  cells. Each channel that crosses costs two of `sv`'s
  objects while a handle of it is held anywhere, of the 128 its cell
  and the cells spawned with it may have at once between them
  (`SYS_OBJECTS_SHARE`, docs/m6.md decision 5):
  a fresh reply channel per request, as `tests.ask` makes, is freed when
  both its handles have dropped. What came unasked takes nothing the
  cell cannot spare: a message with no receiver waits at the head of the
  completion queue when the record's stash, or the channel table for
  the records of its handles, has no room; a cell that then waits on
  other cells alone ends with a message, which a peer can bring about
  by sending it large or handle-laden messages it did not ask for. A
  `spawn` is the exception: the start it waits for is read from behind
  that message and taken out of the queue, so that spawns before the
  first receive of what came unasked do not end the cell, however many,
  by `WAIT`s that return at once while the message is there, since `sv`
  has no op that sleeps until a new event. A queue full of what came
  unasked has no room for a start, and a spawn behind it ends the cell
  as any wait on other cells does. Two
  `rchan`s of one channel that reached a cell by different ways, one of
  them back in a message, are two channels to the runtime and one to
  `sv`, which names one of them in every event: a receiver on the other
  may sleep while its value waits in the first. The
  in-cell path is the measured fast one, 17 ns a round trip against
  some 105,000 across two cells (docs/measurements/lang-a7-actors.md),
  and one branch on the record is all that crossing added to it.
- **Actors.** `spawn f args` starts a new cell from the same binary with
  `f` as its `main` and the arguments as its first message, and returns
  a `cell` handle once the new cell's start is done. `f` has no result, which nobody could await, and no
  block parameter; each parameter is a fixed-size message type that
  crosses cells (section 3), and the arguments are one record of them.
  A `wchan` or `rchan` argument moves into the new cell, as
  every handle does, and `clone` first is how both keep one; a writable
  Memory capability moves too, since write rights to an object are
  exclusive, and the caller's handle is gone after the call. Nothing else is shared: not globals, whose
  initializers run again in the new cell, not the
  persistent root. Sharing is a capability passed on purpose, with
  rights, which `sv` enforces. A spawn names the new cell when its
  function reaches a persistent root (A8g, built): its name is the
  spawner's, `.` and the name given, `spawn counter "fred" out` (a
  string literal after the function, which no argument can be, since a
  spawn's arguments are fixed-size), or the last word of the
  function's namespace when none is (`tests.app.counter.run` is
  `counter`), and its persistent roots are kept under it, in the table
  `sv` names by it (section 3), so that a spawn under the name of a
  cell that has ended finds what that cell kept. Two functions of one
  namespace spawned without a name given have one name, and one table:
  the second is `None` while the first lives, and finds what the first
  kept once it has ended. A name is 1 to 63
  ASCII letters, digits, `-` and `_` (`E010` otherwise), so it holds no
  `.` and a cell names nothing outside its own namespace; a name given
  to a spawn that names no cell, and a named spawn of a function of the
  root namespace with none given, are `E030`. The new cell's own
  namespace is so a child of its spawner's, unless the spawner places
  it under another namespace it holds, which no step builds yet. A spawn
  under a name a live named cell holds is `None`, a name being the chain
  of words from the started cell the spawns began at, which `sv` writes
  as `<spawner>.<word>` and derives the table from, so that two cells of
  one written name under two chains, a started `P.m` spawning `x` and
  the `m` of a started `P` spawning `x`, live at once on two tables: a
  cell holds its name until
  it has ended, which the close of a channel it held says, a moment
  after the drop of its `cell` handle for a cell that drop stops. A
  function that reaches no persistent root needs no name, which the
  compiler knows, so any number of cells run from one, each with no
  table and named in `sv`'s lines by its spawner's name, `#` and the
  entry, as before names. A spawn of a function that spawns a named
  cell names its own, so that a named cell's spawners are all named,
  and `sv` refuses a name from a cell spawned without one. Nothing but
  the 231 bytes of a name in `sv` bounds how deep named cells nest: a
  spawn whose name would be longer ends the spawner, `spawn counter: the
  new cell's name, this cell's and ".fred", is longer than the 231 bytes
  of a name in sv`. A spawn of a function that reaches a root `in` a
  namespace binds that namespace to a clone of one the spawner holds,
  which reads (section 3; A8e). And
  `spawn` takes a `prog` where it takes a function (docs/source.md 11):
  another program, named by its hash, whose one argument is an end of a
  channel the spawner made, the program's boot endpoint. So the language
  has two words for starting something: `go` for a coroutine in this
  cell's memory and `spawn` for a cell with its own. What it costs is
  that every spawn's result can be a refusal: a name a live cell holds,
  a namespace left unbound, and for a `prog` a binary that is not on
  this machine. So `spawn` is an `opt cell`, whether or not it names
  its cell, `try spawn worker` the cell or the end of this one with
  `spawn worker failed: ...`. Decision: every spawn, since whether one
  names its cell is known only from the program's whole call graph, after
  its type is checked, and a type that followed the name would change at
  every spawn of a function when a root is added three calls below it.
  `None` is today `sv`'s `SYS_E_BUSY`: the name a live cell's, or the
  store or heap the cell would have the replicator's for the moment of
  a pull (docs/kvr.md 2); the handles the arguments moved are dropped.
  `spawn` is `SPAWN` (docs/mailbox.md 6):
  the entry index is the root's tag in the frames enum, which parent and
  child, one binary, agree on; the child verifies the first message as
  its entry's arguments and runs the root as its first coroutine, whose
  return ends the cell with 0. The `cell` handle is the Cell capability:
  it moves in a message like any handle, and its drop, at its binding's
  scope exit or by `drop`, ends the cell if it still runs, which `sv`
  reports as `stopped`. A cell that has returned leaves the handle
  inert. The start of a cell is what runs before its entry: the
  runtime's, its globals' initializers and the check of its first
  message. It rings `STARTED` at its end, and `sv` tells the holder of
  the `cell` handle that, and later how the cell ended (docs/mailbox.md
  6). So `spawn` is a suspension point: the coroutine that spawns waits
  for the start while the cell's others run, and gets it once the start
  is done whether or not they ever all wait, since the scheduler looks
  for the start between every two of their turns, which it does not for
  a receive across cells; and a cell that ended in
  its start ends the spawner too, `spawn worker: the cell ended in its start
  (faulted); sv's lines above say how`, since a spawn that gives a cell
  that never ran has nothing to give, and its `None` says the name is
  held; a cell
  stopped in its start is somebody's act, not a failed start, and its
  `spawn` returns it, ended. The end of a cell after its start is the
  holder's to hear, which nothing in the language reads yet: what tells
  a parent that a cell ended is what the cell held, a channel whose last
  `wchan` was the cell's closing with it, which ends the parent's `for`
  over it. A `spawn` that `sv` refuses for its limits ends the
  cell with a message naming them, no free cell slot and
  `SYS_OBJECTS_SHARE` objects a program, since `None` says the name is
  held. A spawned cell has no share of memory and of `sv`'s
  table of its own: what it makes is charged to its parent's (docs/m6.md
  decision 5), so a `memcreate` in a worker is `None` once the program
  as a whole holds its share, 220 MiB of RAM past each cell's first
  4 MiB and of Memory objects together on a machine of 2,048 MiB, and
  what a worker held is the program's to have
  again once the worker has ended, which is a moment after the drop of
  its `cell` handle, and a moment more for a cell the worker spawned:
  the close of a channel a cell held says when it has.

A named spawn, the shape `tests.spawncount` runs:

```
persist count int

fn main = {
  let out, got = channel int
  if let c = spawn counter "fred" out then {
    print "fred " (try recv got) "\n"
  } else print "a live cell holds fred\n"
  exit 0
}

fn counter out wchan int = {
  count = count + 1
  commit count
  try send out count
}
```

- **The scheduler** is runtime code generated per program that uses
  concurrency: a run queue of frame indices, first in first out, each
  coroutine run by a switch on its tag until it returns to the scheduler
  at a suspension point or at its end; `go` takes the root's data stacks
  from the free list and a coroutine's end returns them (section 3).
  When every coroutine is suspended:
  if one waits on a channel that crosses cells, or in a `spawn`, each
  event on the completion queue goes to its channel or its `cell`, read
  in place and released: a
  message to the first coroutine parked in `recv` there, or into the
  record until one comes (a message that fits nowhere waits at the head
  of the queue, and a cell with nothing else to run then ends with a
  message, unless a `spawn` waits for an event behind it, section 4),
  a `TAKEN` or `CLOSED` to the sender or the receivers it
  names, a `STARTED` or `ENDED` to the `spawn` that waits for it; with
  nothing to hand out, one `WAIT`, which carries the
  requests for messages made since. If none does, the program is deadlocked, so
  the cell ends with a report naming every sleeping coroutine and what
  it waits on (`main: await of sink`, `sink: recv on channel 1`,
  `picker: select on channel 2, 3`), the way Go reports its goroutines
  asleep, with exit status 2. A cell whose coroutines wait on other
  cells that will never answer is `sv`'s to report, as a run where every
  cell waits. `main` is the first coroutine and its
  return ends the cell with 0, as `exit` does; in a spawned cell the
  root of its entry is. The same program prints
  the same lines on every run: nothing is iterated in address order, and
  `print` evaluates every argument before it formats any, then writes
  the text with one `WRITE`, so a suspension inside an argument happens
  before anything is written and a `print`'s output is one piece, never
  with another coroutine's inside it.

## 5) What the compiler proves and says

Everything is whole-program and deterministic. The checks: roots (no
reference outlives its root), bounds (every index checked; removing the
checks a linear fact proves waits for a measurement that finds one worth
removing, since the check costs a tenth of a nanosecond per element),
flatness (messages and persistent values), schema (message and
root descriptors). `assert` is a fact and a
check, never an assumption: a model cannot add a fact without paying for
it at runtime, which is the one defense against models learning to satisfy
a checker instead of a program.

Diagnostics are one line each, machine-first:

```
E021 add:2 RootEscapes text -> doc.items
E012 area:1 NonExhaustive Shape missing Dot
```

code, definition and statement index, kind, details. A definition can be
checked alone (`check add`), since the store knows its dependencies.

The codes, by the step that reports them: the front end's `E001
Unexpected` (a keyword in the way is named as one: `got the keyword
"at"`), `E002 Lexical`, `E003 Nesting`, `E004 Limit` (and the tree's
check's, at a constant, for apps past what the app index holds: `more
than 4096 apps`, `more than 4194304 bytes of app entries`, and `its app
entry is 2000157 bytes, past the 1048576 a value of the store holds`,
or `more than 4294967295 bytes` for an `App` past the layout's 32 bits;
"The tree's check"); the checker's
`E005 UnknownType`, `E006 Duplicate` (a definition named `Some` or
`None` among them: `None is the opt constructor`), `E007 Unresolved`,
`E008 Type` (among them a named type of a rec, an enum or another named
type: `a named type is no second name for the rec Point`; a `prog` of
what is no function of the tree, or of a program whose boot channel has
two types; a field of a constant of a record that is no scalar,
`buffer n byte` or `prog T`; and an `in` after what is no view, on a
variant's field, or naming no `cap Memory` field before it: `bytes in
mem names no cap Memory field before it`), `E009 Arity` (an argument or field count, a
named construction that leaves out a field whose type has no zero value:
`Node needs field r: ref int has no zero value`, and a `prog` of a
function with parameters), `E010 Literal` (a literal that fits no
context, a count that is not a literal or a constant from 1 to its
limit, a constant's value that is not literals, constants and operators,
or overflows, divides by zero or shifts by the width or more, and a
string longer than its `buffer`'s count
in a constant of a record: `field name holds at most 8 bytes, got 12`),
`E011 Generic` (among them a `prog` of a template, or of a program whose
boot type names a type variable), `E012
NonExhaustive`, `E013 Discarded` (among them values after a comma where
nothing takes two, `commit a, b`, and, from the memory model's walk, a
value holding a handle used where nothing takes it and no binding holds
it: `Both, which no binding holds: bind it first`), `E014 Immutable` (among them a
write of a record's `in` field or of the handle one names: `Mapped.bytes
is set where Mapped is made`; and an element of a slice written,
referenced or given to a `ref` parameter: `an element of a slice, which
is read-only`), `E015 Escape`, `E016
ReturnFrom`, `E017 Recursion` (a cycle of calls, and a constant defined
through itself: `A -> B -> A`), `E019 Place`, `E020 Flow`; the memory
model's `E021 RootEscapes` (a reference returned, bound or stored past
its root, or through a reference that reaches two or is read out of a
value, a `var` reference retargeted to another root or to one read out
of a value, and a view given to an `in` field that is
not rooted in the binding the construction moves into the handle's
field, a reference rooted in a binding stored into the caller's
storage but as a link: `root -> where`; a reference into a global that
can shrink stored into a value, another global, by its initializer too,
or what a `ref` parameter reaches, or a value a function builds from
one: `gxs -> h.r`, `gxs -> the result of mk`, joined with a reference
into another root: `gxs joined with it`, and a block's or a coroutine's
result: `gxs -> the block's result`, `gxs -> the coroutine's result`;
an `arr` borrowed as a `str` or a `view` where one is wanted, rooted
where it lies, as a reference read from it is: `a -> the result`; a
block's, a branch's, an arm's or a case's value that is used, not a
statement's: one that lies in one of its own bindings, or a reference
rooted in one, holds that binding's data stack until the statement
ends and is a temporary of it, kept past it: `a temporary -> s`; a
reference rooted in a fixed-size binding of the scope, or in a
temporary of its statements that is no data stack, or that may be
either of two roots one of which is, a C local gone with it: `a -> the
block's value`, `a temporary -> the branch's value`; and a value that
holds references, or a reference read out of one, rooted in any
binding of the scope, whatever its stack and wherever they point: `x
-> the arm's value`; and an
argument of `go` that holds a reference, or a block: `m -> the
coroutine`), `E022 Shrunk` (a `trim`, a `drop`, a move of a Memory
capability or a whole new value written over one, through a `ref` too,
and a call of a function that makes one through a `ref` parameter,
under a live reference rooted in it: `what under binding`, or held by
another argument of the call: `xs under argument 1`, or through a
reference that reaches two roots: `r reaches more than one root`, or
one read out of a value: `h.b is read out of h`, or what a block's call
returns: `the value is returned by body`; a
call of a function that shrinks a global, under a live reference into
it or an argument for a `ref` parameter that reaches into it: `gxs
under r, by reset`, and a block that shrinks one: `gxs in a block,
which the function it is given to does not see`; a global that can
shrink shrunk while a value evaluated before in the same form holds a
reference into it: `gxs under a reference into it held elsewhere`; a
reference into a global that can shrink live across a suspension point,
or an argument of the call that suspends or one evaluated before it
that reaches into one, in a program that starts a coroutine: `gxs under
r across a suspension point`; and any of those,
a capability moved into the field an `in` field names among them, after
a reference into it went into another value, a store or an argument of
a call not yet returned, or, one that reaches two roots, any of those
for the scope: `m under a reference into it held elsewhere`),
`E023 Link` (a link target in another array or pool, or in either of
two, a link read from a copy, a copy or a part that holds links stored or a copy given to a
parameter, a construction holding a link kept
elsewhere), `E024 NotFlat` (a message or persistent root type holding a
`ref`, a `view` or, until A12c and A12b, a `slice`, `User holds str`,
or that is one, `ref int is a reference`; and a persistent root's
holding a handle), `E025
Schema` (a type with no layout: one that holds itself, a named type
among them, `Loop contains itself`, a counted `buffer` of a
variable-size element, a capability without a fixed offset in a message;
a slice whose elements hold a slice, a reference, a handle or a link,
`slice str has elements that hold a slice`, and a `ref` of a slice;
a value holding a handle given to `encode`, `store` or `decode`, which
bytes cannot carry; and, from the emitter, a message type on the boot
channel or among `spawn`'s arguments that holds what stays in its cell:
`Held holds task int, which stays in its cell`), `E026 Stacks` (more
than 64 stacks, a value with two growable parts, a growable or sized
element, a value converted to a variable-size `opt` or `packed` outside
a binding, a variable-size argument of `spawn`, and a slice held by what
holds none yet: `opt str holds a slice, which a rec, an arr n T and a
buffer hold, and nothing else yet`), `E027 Moved` (a handle
used after it moved or was dropped: `jobs moved at actors:3`, `jobs
dropped at actors:5`, the place being where it happened, and a view
whose handle a construction moved into a record with it; and the moves
section 4 refuses: `r.reply is part of r`, `m.tx is part of m, which is
no var`, `q is a global`, `copy r
holds a handle`, `for over hs copies a handle`, `tx moved in a loop`,
`tx moved in a block`);
the stacks pass's `E033 Persist` (a persistent root whose type has no
zero value, a schema past 4,096 bytes or 64 levels, or a value larger
than an entry holds beside its schema, a key longer than a tree's, two
roots of one key: `a.lib.k and lib.k are both kept as lib.k`, and a 33rd
root that is not fixed-size); the checker's `E037 Deprecated` (a write
of a deprecated field, by an assignment, a `ref`, an argument at a `ref`
parameter, a `push` or `trim`, or a construction naming it,
`User.age is read and never written`, and a positional construction of
a record or variant with one: `User has the deprecated field age:
construct it by name`); the emitter's refusals of what a later step
brings, each naming the construct: `E029 Actor` (a variable-size message
type other than an `arr` of fixed-size elements on the boot channel,
among `spawn`'s arguments, as the values of a channel given to either,
or in `decode`: with the program that sends one), `E031 Raw` (`raw fn`, `asm`, `at`, `align`, `section`: A9),
`E036 Prog` (`prog f` in a program, until spawn of a `prog`, A8g, and
`start`, docs/source_plan.md G4: `prog worker: a program's hash in
another's binary waits for ...`; and a constant of a record in one, until
a program reads one: `CARD: a constant of a record, which no program
reads yet`), and `E032 Undefined` (a function declared without a body
is called); the checker's `E034 Select` (a `select` with no cases) and `E035 Timer` (`sleep`, until `sv` has a
timer op); a global whose initializer suspends is `E020 Flow`, and a
value holding a handle discarded in statement position `E013 Discarded`;
and the names table's `E028 Namespace` (a namespace and a definition of
one name in one namespace: `scene is a namespace and a definition`); and
the emitter's `E030 Persistent`, a spawn's name where it has none to
give: a name given to a spawn whose cell keeps no root, `spawn idle
"x" names a cell that keeps no persistent root`, and a named spawn of a
function of the root namespace with none given, `spawn worker names its
cell, and the root namespace has no word for it: write spawn worker
"name"`, or of a function whose namespace's last word is longer than a
name, `spawn w.<word>.run names its cell by <word>, longer than a
spawn's name of 63 bytes`; and the checker's `E010` for a name given
that is no word, `a spawn's name is 1 to 63 letters, digits, - and _,
got "a.b"`.

### The stack report

When a program is clean, `lang check` prints its stacks on stdout, one
line per item, deterministic, a definition outside the root namespace by
its full name. The definitions of the tree's root namespace, the
prelude, are left out, which in a tree whose program is rooted at the
root leaves that function out too:

```
stacks 5
root doc 0
global log 1
fn main 2..3 xs=2 name=3
block main:4 none
fn filter T=int {main:4} 4..4 out=4
```

The program's stack count; each persistent root whose type is not
fixed-size and each variable-size global with its stack, in definition
order; then each function instance and each block in the order the
checker made them, with the stacks it uses (`none`, or a range from its
base) and what is on them: a local or parameter copied in by name, a
temporary as `tmp`, in the order they are made. An instance is named by
its function, the type bound to each of its
type variables and, for each block it takes, the definition and statement
the block is written in (`.2` for the second block of a statement); a
block by that place. Stacks are numbered from the roots and globals up; a
callee's begin above everything its callers hold at once, so sibling
callees share numbers. `lang/test.sh` compares the report with a test's
`-- stacks:` lines when it has them.

After it, the suspension report (section 4): one line per instance and
block that suspends, named as above and in the same order, `suspends fn
fetch`, `suspends block main:4`, `suspends fn each {main:4}`; nothing
when none does. A root `go` or `spawn` starts ends its line with its
stack need, `suspends fn fetch need 2`, the stacks taken for it from the
free list (section 3), in a spawned cell as here, and a root that never
suspends has a line of its own, `go fn square need 0`. `lang/test.sh` compares the lines without their first word with
`-- suspends:` lines.

## 6) The store and the projection

[docs/source.md](source.md) specifies this section's design in full and
changes parts of it: two hashes per definition, namespaces, history and
merge. It replaces this section as its steps land.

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
- **Where it lives.** In a key-value store of our own, a tree (section
  2, "The source graph"; docs/source.md 4): on the Mac a file that
  `lang graph` reads, and on the OS the source cell's default store
  (docs/source.md 1), read by the same inspector that reads capabilities
  and the scene tree (docs/project.md, M5), so the desktop graph and the
  code graph are one graph.

## 7) Scope for a first version

In: the types of section 2; `rec`, `enum` and `packed`; `fn` with generic
parameters and trailing blocks; `if`, `for`, `loop`, `while`, `match`,
`return from`, `assert`, `panic`, `try`, `if let`; two results; globals; constants;
one `persist` root; the `sys` surface over `cell/sys.h`;
`channel`, `wchan`, `rchan`, `send`, `recv`, `clone`, `drop`, `select`, `go`, `await`,
`spawn` and `cell`; `print`; the `raw` subset for the runtime.

Out, until an app needs it: `stack T` (grow-shrink), slot and slice pools
as a library, strings beyond `str` and `print` (section 3, "Slices"):
comparison, search, formatting into one; read-only references beyond a `slice`,
`sleep` and timers, `move` on a send (hand over
memory without a copy), a variable-size message across cells other than
an `arr`, a `select` that waits on a send to another cell, modules beyond one program, traits or interfaces (ADTs are the
only dispatch), operator overloading, threads and closures (never).

The compiler is C11, on the Mac and in the source cell (docs/source.md
10), emitting C11 against `cell/`, so it is clang and lld on the Mac to
the end. A compiler in the language itself, running in a toolchain
cell, is a later bet, not a first-version goal.

## 8) Open questions

- Persistent roots (section 3) leave to the rest of A8: a spawn's name
  computed at run time, where a literal is all a spawn takes now; the
  words that make and open an `obj T`;
  a check at build of a root's type against the forms it had in earlier
  commits of the source graph, which would refuse a change the start now
  ends the cell for;
  and large bytes
  that never change, named by their hash, which a `slice` past a
  threshold is to be kept as (section 3, "Slices") and which is not
  designed (docs/blobs.md has the questions).
- A root's key depends on the namespace of the program's root function,
  which a program's hash does not cover, since a function's code hash
  holds its bare name (section 2, "The two hashes"): two programs of one
  hash in two namespaces that reach one root keep it under two keys,
  `x` and `a.x`. A program that has roots needs its namespace in its
  hash, or keys relative to something the hash covers; it matters once
  a program is started by its hash (docs/source.md 8).
- Across cells the runtime works around three things `sv` does not say
  (section 4, docs/mailbox.md): a cell stands on an endpoint from the
  moment a capability with RECV is in its table, so messages reach it
  before it could ask, and a cell that ends or passes the `rchan` on has
  lost them, where a capability that arrived counted, with no credit,
  would lose none, and none would sit unasked at the head of its queue;
  no event says when a full queue has room or when a send with
  `SYS_MSG_NOW` would complete, so a seventeenth message on a channel is
  a false `send` and a `select` does not wait on a send to another cell;
  and no op says what a capability is, so a field's type is the sender's
  word. Each is a change to `cell/sys.h` and `sv`, to be made with the
  app that meets it.
- A program's own code may use FP and SIMD registers, and the first such
  instruction after a VM entry traps for the lazy restore of that state:
  5 microseconds under nested virtualization
  (docs/measurements/lang-a7-actors.md), which a coroutine pays when it
  copies a record with them right after the cell was woken. The
  generated runtime uses none. A program with no float could be compiled
  without them altogether.
- The runtime's scene library (cell/scene.c) is one object: its font,
  its ring and its channel share state that only `cell_scene_open` sets,
  so a program that owns its channel in the language cannot borrow the
  runtime's font and `tests.clicker` carries the glyph table. A font the
  compositor holds, or a runtime function that gives the atlas's bytes,
  removes the copy; the language changes nothing either way.
