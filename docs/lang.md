# G language specification

G is Garden’s statically typed app language. A program consists of a root
function and the definitions it reaches. A cell runs one compiled program
on one thread. For where a program lives, the mistakes to avoid and build commands, see the [G primer](lang-primer.md).

| To look up | Section |
|---|---|
| Tokens, line endings and name lookup | [Lexical](#lexical) · [Semicolons](#semicolons) · [Namespaces and files](#namespaces-and-files) |
| Declarations, values and control flow | [Types](#types) · [Definitions](#definitions) · [Blobs](#blobs) · [Expressions and statements](#expressions-and-statements) · [Units](#units) |
| Mutation and lifetime | [Evaluation order](#the-order-of-evaluation) · [Binding and references](#binding-and-references) · [Links](#links) · [Slices](#slices) |
| System operations and data exchange | [Builtins](#the-abi-generated) · [Message layout](#messages-are-flat) · [Persistent roots](#persistent-roots) |
| Concurrency and ownership | [Coroutines](#coroutines) · [Handles](#handles) · [Channels](#channels) · [Cells](#cells) |
| Compiler output and source tools | [Diagnostics](#5-what-the-compiler-proves-and-says) · [Stack report](#the-stack-report) · [Source tools](#6-source-tools) |

## 1) Program model

- The unit of definition is a function, type, constant, global, persistent
  root. Definitions resolve independently of file order. The source graph
  stores their canonical text and resolved references.
- The [native compiler](native_compiler_plan.md) turns G into machine code
  against the cell runtime. The compiler specializes generic
  functions and types and checks the whole program. Function calls cannot recurse.
  Trailing blocks are statically bound. G has no closures or function pointers.
- Storage consists of static data, a native call stack, data stacks for
  values sized at run time, and persistent storage. G has no general heap. Each borrow has a root
  that bounds its lifetime. Portable values carry inline data and relative links.
- Cells communicate by typed channels and capabilities. Coroutines in one cell
  cooperate at suspension points. `assert` checks its condition at run time.
  There is no unchecked language mode.

## 2) Syntax

### Lexical

| Token | Spelling |
|---|---|
| Values, functions, fields, primitive type words | `[a-z][a-zA-Z0-9_]*` |
| Namespaces | `[a-z][a-z0-9_]*`. A namespace names a file, and some file systems ignore case. |
| User types, variants, constants | `[A-Z][a-zA-Z0-9_]*`. Constants conventionally use `UPPER_CASE`. A constant used as a [unit](#units) may be a lower word. |
| Blank local binding | `_` |
| Absolute name | `@` immediately followed by a name, as in `@std.scene.put`. A detached `@` is `E002`. |
| Integer | Decimal digits or `0x` followed by hexadecimal digits. |
| Decimal | Digits, `.`, digits. Numeric literals take their type from context. Without a numeric context, integer literals default to `int` and decimals to `float`. An integer literal can supply a floating-point value. |
| Unit | A constant's name directly after a decimal integer or a decimal, as in `12ms`, `2.5cm` and `4KB`. [Units](#units) |
| Boolean | `true`, `false` |
| String | Double-quoted bytes on one line. Escapes are `\n`, `\r`, `\t`, `\0`, `\"` and `\\`. Type `str`. UTF-8 is a convention. |
| Comment | `--` through the end of the line. Write `a - -b` to subtract a negation and `- -b` to negate one, as the renderer does. |

The lexer reserves the following words.

```text
fn type rec enum global persist const use let var ref copy if then else for in
loop while break continue return from match assert panic try go await spawn
select default raw asm at align section true false
```

`deprecated` is contextual, and `until` is a word only at the head of a
`select` case. `Some`, `None` and `it` cannot name definitions. They denote the option
constructors and an implicit block parameter, respectively. Type words such as `arr` and `buffer`
are ordinary lower-case words in name positions.

### Semicolons

A semicolon terminates a definition, statement, `match` arm or `select` case.
The lexer supplies one at a newline or end of input after a name, literal, `_`,
`true`, `false`, `break`, `continue`, `return`, `use`, `)`, `]` or `}`. A trailing
comment preserves this rule. Other tokens continue the line. The final
terminator before `}` is optional. No statement begins with `else`, so a line
that does continues the nearest open `if` before it, past the supplied
semicolon. A written `;` before `else` ends the `if`. The canonical form puts
`else` on the line of the branch before it: `} else {`.

Keep call arguments on the same logical line.
Break an expression **after** an operator and a field list after a comma.
A misplaced newline can produce two valid statements. For example, a line
`let y = a` followed by `-b` binds `a` and discards the negation.
`type Unit = rec;` needs its explicit terminator because `rec` continues a line.

### Namespaces and files

`src/tests/clicker.g` defines namespace `tests.clicker`. Its child namespaces
live under `src/tests/clicker/`. A namespace may have a file, a directory or
both. A directory contributes a namespace when it contains a `.g` file
anywhere below it. An empty `.g` file also defines its namespace.
The root namespace, or **prelude**, lives in `src/prelude.g`. `prelude`
cannot be a child of the root. Each `.g` path must spell a valid namespace.
Other file extensions are ignored. Constructors belong to their enum’s
namespace. A definition and a child namespace cannot share a name (`E028`).

Garden uses `sys` for system cells and the Bedrock interface, `std` for
shared libraries, and `tests` for test programs. An author can use a username
as a top-level namespace, for example `rsms.pong` in `src/rsms/pong.g`.
This is a naming convention. Lookup and access follow the usual rules.

1. Resolve an unqualified name among locals, then in the current namespace,
   then in successive parents through the prelude, then among builtins.
   A local hides a definition of the same name. A new
   binding cannot reuse a visible local name.
2. For `a.b`, the first `a` found decides the interpretation. A local or
   value selects a field. A namespace selects a member in that namespace.
   A missing qualified name is `E007`. The same lookup applies to a variant
   constructor in a construction and to an arm's head.
3. `@a.b` starts at the root regardless of shadowing. Components traverse
   namespaces up to a definition, then fields of its value. `@f` names a root
   definition. An absolute type name ends in an upper-case word. `@` cannot
   mark a declaration, binding or field label. The kind in `cap Memory` is
   literal. It does not resolve to a definition.

**Block-scoped namespace names.** In a block, `use std.fs` binds the last
word of a namespace path as a qualifier. Write `fs.open` or `fs.FileInfo`
from that point through the end of the block, including nested blocks.
Function signatures and earlier statements use the names visible there.
A declaration can occur anywhere in the block, including after its last
executable statement. It has no runtime effect or statement number.

`use foo.bar foo.cat lol.mouse` binds the paths from left to right, just as
three successive declarations would. A path resolves like a namespace
qualifier, starting at the root for `@foo.bar`. Its target must be an
existing namespace. A visible local or alias of the same binding name is
a duplicate (`E006`), in either declaration order. A `use` in a nested
block ends with that block, so sibling blocks can reuse the name. Import
expands every aliased reference, including an unresolved member. For
example, `use std.fs` followed by `fs.typo` stores `@std.fs.typo`.
A draft keeps the entire missing suffix even at the maximum namespace depth.
An unknown target of the directive itself is an import error (`E007`).

Stored definitions written before `use` became a keyword can contain an
identifier named `use`. Editable text spells that identifier as `` `use` ``. The stored full form
uses the original three bytes so existing hashes remain valid. Canonical layout
counts the identifier’s three columns to preserve its line breaks and implicit
semicolons. An explicit display width counts the backticks too.

**Comments and order.** A namespace stores its definitions and free comments
in author order. A comment immediately preceding, inside or beside the end of
a definition belongs to that definition. Consecutive comment lines immediately
following an end-of-definition comment can continue it. A separate run outside
a definition followed by a blank line or end of file is a free comment. The
first free comment at the top describes the namespace. Later free comments are
headings. A lone `--` followed by a blank line denotes an empty namespace
comment when a heading comes first.

One definition has one comment. Strip `--`, at most one following space or
tab, and trailing spaces and tabs. Join the lines in order with newlines.
Use `--` for an empty line within the comment. Remaining indentation is
significant to its Markdown text. The renderer puts the comment above the
definition. In standalone texts, comments between definitions belong to the
following definition and trailing comments belong to the text.

**Canonical form.** The short form uses the shortest name that resolves to
the same definition with the same locals in scope, including `@` when needed.
After the number `0`, where that name would begin with `x` and read as a
hexadecimal number, it writes the full name, `0@my.xb`, which a `use` can
shorten when the name it binds does not begin with `x`. A definition in which
no name would join its number that way is rendered as if there were no such
rule, so the rule does not change its `use` directives.
The full form qualifies every reference to a definition with `@` and its full
name and omits the directives. The short renderer considers repeated
namespace prefixes in the smallest block containing their references.
It tries the largest potential saving first and keeps a directive when
it reduces the definition's rendered byte count at 100 columns. The result
must fit the stored definition's source-byte and token counts, so the same
projection remains editable in a tree at either limit.
A binding or reference that would be captured keeps its original meaning.
`fmt` of a tree, `show` at every width and graph export choose the same
aliases. At a narrow width a group can wrap into successive directives.
Formatting standalone text preserves written directives because
the namespace tree is unavailable. Both forms leave declaration names, bindings, fields, builtins, type variables,
capability kinds and `asm` operands bare. An unresolved absolute name keeps
its spelling. An input may mix short and full references.

The file renderer uses 100 columns and two-space indentation. Blocks with
multiple statements and `match` or `select` with multiple arms always break.
Records with more than three fields put each on its own line. It emits
terminators only for empty records. Free comments have a blank line on either
side. Adjacent definitions have a blank line between them unless both have the
same kind, fit on one line and lack comments. An empty header is kept only to
distinguish a following heading. Standalone texts keep their order without
the inter-definition blank lines.

### Types

A type constructor precedes its arguments. Lower-case type words in a type
position retain their meaning even under a local of the same name. At the
head of an ordinary call a local hides a builtin.

| Type | Values and storage |
|---|---|
| `int`, `i8`, `i16`, `i32` | Signed integers of 64, 8, 16 and 32 bits. |
| `byte`, `u16`, `u32`, `u64` | Unsigned integers of 8, 16, 32 and 64 bits. |
| `float`, `f32`, `bool` | Binary64, binary32 and a one-byte boolean. |
| `Name` | A declared record, enum or named type. |
| `Name T U` | An instance of a generic record or enum: its name before one type for each parameter. |
| `arr n T` | Exactly `n` inline elements, without a length prefix. |
| `arr T` | Inline elements following a length fixed at construction. |
| `buffer n T` | Inline storage for up to `n` elements and a current length. |
| `buffer T` | Contiguous buffer that grows in place on its data stack or in a persistent root. |
| `view T` | Writable borrow of contiguous elements, address and length, 16 bytes. |
| `slice T`, `str` | Read-only sequence, 16-byte header. `str` means `slice byte`. |
| `ref T` | Read/write reference with a static root. |
| `link T` | Signed 32-bit offset from its field to a `T` in the same pool or array. |
| `opt T` | `Some v` or `None`. A value option has a tag and payload. `opt ref T` uses null and `opt link T` uses offset zero. A slice has no option: `opt str` is `E026`, so hold the slice in a record and take an `opt` of that. |
| `packed E` | Enum `E` sized to the end of its active variant. |
| `cap K` | Capability handle. Kinds are `Memory`, `Channel`, `Mailbox`, `Display`, `Input`, `Instance`, `Clipboard`, `Space`, `Any`. |
| `wchan T`, `rchan T` | Write and read handles for a channel of `T`. |
| `task T`, `cell` | Coroutine result handle and spawned-cell handle. |
| `prog T`, `prog0` | 32-byte code identity of a program accepting a transferable `T` or no argument, respectively. |
| `cap prog T`, `cap prog0` | Owned handle to an exact prepared entry with the corresponding signature. |

An array or buffer count is an integer literal or integer constant in
`1..4294967295` inclusive. In a declaration `arr N Item` has count `N`
and `arr Item` has no count. In expression syntax a name in that position
is a count if it resolves to a constant. Thus `channel arr Item DEPTH`
has element type `arr Item` and channel depth `DEPTH`. A local is never a
count. Use `arr n T`, `buffer n T` or `buffer T` as a value to construct its
zero value. `arr T` has an empty default in storage, but no stand-alone empty
constructor. `copy` of a view or slice constructs an `arr T` of that length.

An argument of a generic type's name is one word, as in `Pair int Msg`, or a
type in parentheses, as in `Pair (opt int) (Box str)`. A name takes every
type that follows it, and exactly as many as its type has parameters
(`E009`). The other constructors take a whole type, so `ref Pair int str`
and `opt Result int Status` need no parentheses. After `arr` or `buffer`
without a count, a name before a type is the count, so write
`buffer (Box int)`. `arr 4 Box int` has its count. Where a type is written
as an expression, a generic type's name and its arguments stand in
parentheses: `channel (Pair int str) 4`, `decode (Box int) bytes`.

Elements of arrays and buffers must be fixed-size. A tuple with a
variable-size field needs separate backing for that field. Using it as an
array, buffer or slice element is `E026`, including under an option, and so
is using it as a field of a record or variant. A record or variant
can have at most one variable-size field, last. By-value cycles have no
layout (`E025`). Recursive structures can use relative links. Layout follows
the aarch64 C ABI with natural alignment and padding. The checker represents
fixed-layout sizes and offsets in 32 bits (`E004` if the size exceeds
0xFFFFFFFF bytes). A record is a struct,
an ordinary enum has a byte tag followed by storage for its largest variant, and a
handle occupies eight bytes. A variable-size field contains its prefix inline.

Implicit conversions depend on the destination. A writable place can supply
a `ref T` parameter. An array or buffer can supply a `view T` or `slice T`,
and a view can supply a slice. A `T` can supply `opt T` as `Some`, after
those conversions: an array or buffer can supply `opt view T`, and a writable
place an `opt ref T` parameter. That `Some` is never made of an option: an
option fits another option only where its element keeps its bytes, the same
type, a named type and its structure (under further options too) or a
capability as `cap Any`, and an `opt ref T` initializes an `opt link T`. No
other conversion is made under the tag, so an `opt arr 4 byte` is no
`opt view byte` and an `opt int` no `opt opt int` (`E008`); unwrap the
option and convert its value. A reference can initialize a matching link,
and a variant value can initialize its `packed` enum. Channel ends fit
`cap Channel`. Ordinary `cap K` values and channel ends fit `cap Any`.
A program capability keeps its signature and cannot be converted to `cap Any`.

### Definitions

```
type Point = rec x int, y int
type Shape = enum Dot | Circle radius float | Rect w float, h float
type Count = int
type Pair A B = rec a A, b B
type Result T E = enum Ok value T | Err error E

const LIMIT int = 4 * 1024
global origin Point = Point { }
persist visits Count

fn divmod a int, b int -> int, int = a / b, a % b
fn twice x T -> T = x + x
fn each n int, body (fn int) = { for i in 0..n { body i } }
```

- **Function.** `fn f p T, q U -> R = expr`. Commas separate parameters and
  result types. Omit `->` for no result. A function has a body. A [builtin declaration](#the-abi-generated) omits it. A program entry has zero or one transferable parameter and no result.
- **Generic function.** An untyped parameter introduces a type variable.
  An unbound upper-case type name in a function signature can name one
  explicitly. Arguments must determine a consistent binding for each
  variable needed by the call. The compiler checks and emits each instance.
- **Block parameter.** `(fn T -> U)` receives a trailing block. A unary block
  uses `it` or an explicit parameter. Write `{ a b => expr }` for two.
  A block can access the caller’s locals, can run more than once, and cannot
  escape the call. The function taking it and the block are inlined.
- **Record and enum.** `type R = rec f T, g U` declares fields in order.
  `type E = enum A | B f T` assigns tags in variant order. A record or variant
  field marked `deprecated` after its type is readable. Direct writes, `ref`,
  a view of it, mutable arguments, `push`, `trim`, positional construction
  and explicitly naming that field in a construction are `E037`. A range of
  it is read where a slice is expected and where it is copied, printed,
  looped over, measured or indexed. Whole-value copies carry the field.
- **Generic type.** `type Pair A B = rec a A, b B` gives a record or an enum
  parameters, one upper-case letter each and at most eight. In its fields a
  parameter is a type, whatever definition has its letter. `Pair int str` is
  an instance: a type of its own with the parameters filled, laid out,
  checked and emitted as a written record is. Two instances are one type
  when their arguments are the same types, so a `Box Px` is no `Box int`,
  and no conversion reaches inside an argument. A field may name its own
  type, as in `next opt link Node T`. A type whose instances never end, such
  as a field `Grow (Box T)` in `Grow T`, is `E004`. A parameter needs no
  field, so `type Handle K = rec id u32` tells one handle from another. A
  named type takes no parameters (`E008`), and `packed T` of a parameter is
  refused (`E008`).

  A construction and a pattern write no arguments: `Pair { 1, "one" }`,
  `Ok { n }`, `match r { Ok v => v; Err e => 0 }`. The values bind the
  parameters, and so does what the place wants when its type is written
  whole: a declared result, a field, a parameter without a type variable.
  A parameter that neither binds is `E011`, as for `let r = Ok { 1 }`, and
  one bound to two types is `E011` too. A variant without fields takes its
  type from the place alone. A generic function takes an instance by its
  pattern: `fn first p ref Pair A B -> A`.
- **Explicit enum tags.** `enum#T` names the tag’s type: `byte`, `u16`,
  `u32` or `u64`. Each variant then declares a unique unsigned decimal or
  hexadecimal integer literal that `T` holds. It may declare fields after
  the tag. An ordinary `enum` writes neither.

  ```g
  type Shape = enum#u32 Circle#100 r float | Rect#0x200 w float, h float | Dot#101
  type Kind = enum#byte Move#1 | Button#2 | Key#255
  ```

  On aarch64, the little-endian tag comes first, at `T`’s size. A union
  holds the variants’ fields at their natural alignment. Every `Shape`
  occupies 24 bytes with alignment 8. Bytes 4–7 are padding.

  | Variant | Bytes 0–3 (tag) | Bytes 8–15 | Bytes 16–23 |
  |---|---|---|---|
  | `Circle` | `64 00 00 00` | `r` | unused |
  | `Rect` | `00 02 00 00` | `w` | `h` |
  | `Dot` | `65 00 00 00` | unused | unused |

  `packed Shape` occupies 16 bytes for `Circle`, 24 for
  `Rect`, and 4 for `Dot`. An enum with only fieldless variants occupies
  its tag alone, so a `Kind` is one byte. Use `match` to read fields. The
  tag type’s conversion reads the tag: `u32 shape`, `byte kind`.
  `decode Shape bytes` needs exactly 24 bytes, a known tag and a valid
  active payload. A [persistent root](#persistent-roots) holds an explicit
  tag of `u32` only (`E033`).
- **Named type.** `type Name = T` creates a distinct type. `T` cannot itself
  name a record, enum or named type. A named value and its underlying type
  fit each other at the outermost level of a type comparison, unless `T` is
  a number, which fits one way (next). Two distinct names never fit each other. `wchan Msg` and
  `wchan arr byte` differ even for `type Msg = arr byte`. Generics
  distinguish the name from the underlying type. Emission uses the
  underlying representation.
- **Named number.** `type Px = int` declares a quantity. A `Px` fits where
  an `int` is wanted, as an argument, an index or a result. An `int` does
  not fit where a `Px` is wanted. Fitting literals supply a `Px`. A number
  becomes one through a [unit](#units). An operator takes no `Px` beside an
  `int` but as [Units](#units) says, and the branches of an `if` or a
  `match` are not a `Px` and an `int`: write `int p` there.
- **Point.** `type MonoTime = point Duration` declares a named number whose
  values are places on a line that `Duration` measures. [Points](#points)
  has its operators. `point` is a word here alone, directly after the `=`
  of a type definition. Everywhere else it is a name.
- **Global.** `global name T` optionally takes `= expr`. Each cell has its own
  storage. Initializers of reachable globals run after persistent roots open
  and before entry, in the [program's order](#reading-and-checking), or as
  written for a standalone `.g` text. A global starts at its zero value.
  An earlier initializer may read or write it. Its own then replaces what is
  there, and a handle stored there early stays open until the cell ends.
  An initializer may start a coroutine but cannot suspend.
  A global needs an initializer if its zero-filled storage would contain
  an undeclared tag or an empty Program handle. Use `opt cap prog T` to
  start with `None`. Access before a required initializer finishes ends the cell.
- **Constant.** `const NAME T = expr` has no address. For scalar `T` (including
  a named scalar), fold literals, constants and operators with checked
  arithmetic. Overflow, zero division and invalid shifts are `E010`. A `str`
  constant takes a string literal or a [blob](#blobs). Constant dependencies must be acyclic,
  including paths through globals. A constant with a lower-case name, such
  as `ms`, can be named only as a [unit](#units).
- **Record constant.** Each field must be scalar, `buffer n byte` or `prog T`.
  Supply a foldable scalar, a string literal or string constant of at most
  `n` bytes, or `prog f`, respectively. Named construction may omit fields
  with a zero value. The compiler lays out the record as `encode` would and
  checks its computed sizes, alignments and offsets against C. A program that reads a record constant in
  executable code is `E036`.
- **Persistent root.** `persist name T` declares durable state with a zero
  initial value. [Persistent roots](#persistent-roots)

`prog f` denotes the code hash of the program rooted at the named function.
A program entry has a body, no type variables, no result and zero or
one [transferable argument](#channels-across-cells). The declared
parameter determines `T`, including every nested Channel direction.
A function taking no arguments has program type `prog0`. Its interface
differs from both `prog arr byte` and `prog rchan arr byte`.
`decode prog T bytes` and `decode prog0 bytes` accept exactly 32 bytes.
Resolution checks the code and the expected structural argument hash.
The bytes alone establish neither a declaration's identity nor authority.
Programs may receive, store, encode and spawn these values. Compiling
`prog f` embeds the 32-byte hash. Only a function call, `spawn coro` or
`spawn cell` makes the target's implementation part of the caller's executable.

A `cap prog T` names a live prepared entry on this instance. Receive it
over a Channel or as a startup grant. Moving it transfers ownership.
Dropping it or leaving its scope releases the reference. It has no zero
value, cannot be cloned, encoded or persisted, and cannot be made from
a code hash. Use `opt cap prog T` for a choice that may be absent.
The structural entry hash includes the full signature, even under an
option or Channel. `cap prog0` takes no argument. It can bind a generic
`T` as a whole, but it has no argument type to bind in `cap prog T`.

### Source identity

`sourceof f` yields an ordinary `arr 32 byte` containing the exact
[bound source hash](source.md#sharing-source-by-hash) of a statically
named G function with a body or a named type declaration. For a type,
the bytes identify its declaration and dependencies. Two records with
identical layout can have distinct source hashes. A session creator can save
`sourceof open_file` in the file's header. A variable holding a program
value cannot identify the source revision.

The name binds as an ordinary source dependency. The compiler computes
the source group and any recursive member selectors with the expression
still in the source. A function can name itself, and two functions can
name each other. The compiler then includes the same 32 bytes in the
consumer's code hash and executable. Editing an attached comment anywhere
in the target's source closure changes those bytes. Unrelated edits leave
them alone.

The expression alone neither checks the target's body nor builds it.
Reading the array needs no service or allocation. It grants no authority
and installs no pin. Each reached expression takes four of the 65,536
compiler slots shared with record constant fields. Exceeding the limit
fails compilation. Existing declarations named `sourceof` take precedence.

### Blobs

A blob constant gives a program the bytes of a blob, such as a font, a
shader or a certificate, without copying them into its source or its
executable.

```
const FONT str = blob "AvmUQ4BE3LAWMBDcMzjSmEqddYZ4FzDPZM5tJh5DX7mm"
```

The value of the constant is the word `blob` and a string literal holding
a Blob ID in base58, the spelling of every hash and id a person sees.
[Hashes in Home](home.md#2-the-window). `blob` is a word here alone,
directly after the `=` of a constant and before a string literal.
Elsewhere it is an ordinary name. The constant's type is a `str`. Another
type is `E008`, and a string that is not the base58 of exactly 32 bytes
is `E010`.

When Source reads a [directory selection](source.md#a-directory-selection),
a literal starting with `./` may instead name a selected asset relative
to the directory root. Use the exact path bytes without escapes.
The stored source always contains the base58 ID.

**The id.** A Blob ID is SHA-256 of a 64-byte public descriptor with
zero timestamps. A v1 descriptor contains the length and the SHA-256
of the bytes. `lang blob <file>` prints the v1 ID, and
`garden blob put <file>` stores the bytes and prints that ID.
To declare a remotely pageable blob, use the base58 spelling of
`info.blob` returned by `SHARE_EXPORT_RANGE` on the publishing instance.
This v2 descriptor contains the length and the digest of the ordered chunk
manifest. The two IDs differ for the same bytes.
[Verified public ranges](file_system.md#first-touch-of-a-public-range)

The source names no file,
and the compiler never reads the bytes. `make` does read the files of the
image's catalog that are in `src/` (the Makefile's `SYSTEM_ASSETS`), and
stops when no blob constant in `src/` has the id of one, since init would
refuse each program that names the file's older id.

**Value.** A blob constant is a `str`, a read-only `slice byte`, wherever
its name is used: index it, slice it, take its `len`, loop over it, pass
it, or store it in a global or a record. Writing an element is `E014`, as
for any slice. The slice has a stable address and length for the cell's
lifetime. For a remote range, reading a byte faults in its verified chunk.
After binding, asking for the length or taking a slice fetches no further payload.
Every cell of a program runs the global initializers, each spawned one
too, so a blob that an initializer uses is mapped in each. The compiler does not hold the bytes, so a blob constant fills no `buffer n byte` field
of a record constant.

**Slots.** The compiler lists the distinct ids of the blob constants the
program reaches in bytewise order, one slot each. Two constants of one
blob share its slot. `lang assets src <program>` prints each slot's number
and id. The executable records each slot's id. At start init supplies one
read-only Memory object
([layouts](source-build.md#executables-with-blob-constants)). When the
system image's public catalog holds complete payloads for every
slot, that Memory is the catalog itself: a count, a length and an id for
each entry, then the entries' bytes. It is copied for no program
and charged to none, and the program can read all of it: every blob in it
is public. Otherwise the Memory is a one-page blob table. Each slot
names a catalog entry, a local record or a pager for its declared ID.
An image-installed v2 descriptor binds its pages at first use of the
constant in each cell, including a first use that only asks its length.
The runtime acquires its first verified chunk before exposing the slice.
An unavailable first chunk, missing filesystem or filesystem bootstrap
role yields an empty slice for that cell’s lifetime. Corruption or a
resource error ends the cell. After binding, an unavailable later chunk
ends the cell on its read.
Other declarations follow the ordinary launch checks. A writable mapping ends the cell with
`SYS_E_RIGHTS`, and a malformed catalog or table or one that lacks a slot with
`SYS_E_BOUNDS`. A store blob that cannot be mapped ends the cell at that
first use with the error, `SYS_E_FULL` when its slot has no room for the
blob's objects. A named spawn uses its enrolled program's mapping and a
same-binary spawn inherits its parent's.
[Executable blobs](file_system.md#blob-constants-in-g)

```mermaid
flowchart LR
    F["file bytes"] -->|lang blob or garden blob put| D["const NAME str = blob id"]
    F -->|SHARE_EXPORT_RANGE returns v2 ID| D
    D -->|compile: slots in id order| X["executable manifest"]
    X -->|start: bytes by id| I["init"]
    I -->|one read-only Memory| C["cell: a str per slot"]
```

**Identity.** A blob constant's code hash is its type and the id.
[The two hashes](#the-two-hashes). New bytes are a new id, which changes
the code hash of every definition that uses the constant.

| Blob rule | Limit and failure |
|---|---|
| Slots | 60 distinct blobs in one program, whose IDs fit one message. More is `E004` when the program is built. A program shared or installed by hash reaches at most 60 together with the programs it names. The slot's share pays for the bound objects and for the extents its cells open. |
| Bytes | Image-catalog slices point into catalog Memory. A flat local record maps in the cell's Space window. Extent-backed local records and remote ranges share a 1 TiB address range. First touch opens a 16 MiB local extent or one verified 2 MiB remote chunk (shorter at the end). Each cell keeps at most 64 of these mappings and closes its oldest to make room. See [mapping a whole body](file_system.md#mapping-a-whole-body) and [first touch of a public range](file_system.md#first-touch-of-a-public-range). |

### Zero values

`R { field = v }` initializes omitted fields to their type’s zero. `R { }`
omits all fields. A positional construction must supply every field in
declaration order. An omitted field without a zero is `E009`.

| Type | Zero |
|---|---|
| Numeric, `bool` | Numeric zero, `false` |
| `opt T` | `None` for every `T` |
| `arr T`, either `buffer`, `slice T`, `str` | Empty |
| `arr n T` | `n` zero elements if `T` has a zero |
| Record | The zeros of all fields, if all exist |
| `enum#T`, including `packed` | Variant tagged zero, if present and all its fields have zeros |
| Ordinary enum, including `packed` | First variant with its fields’ zeros, if all exist |
| `prog T`, `prog0` | 32 zero bytes |
| Bare `ref`, `view`, `link`, capability, channel end, `task`, `cell` | No zero |

### Expressions and statements

| Form | Rule |
|---|---|
| `f x y`, `f (g x) y`, `f ()` | Application by juxtaposition. Parenthesize a nested call. A bare function name is neither a call nor a value. A comma ends a call. |
| `{ stmt; expr }` | Block. Statements run in order. The final expression supplies the block’s value. A block also stands alone as a statement. |
| `let x = e`, `var x = e` | Bind an inferred type. `var` permits reassignment. `let a, b = f ()` destructures two results. |
| `place = e` | Assign to a writable binding, field, element or reference target. |
| `p.x`, `xs[i]`, `xs.len`, `xs[a..b]` | Field, checked index, length (`int`), checked half-open range. Require `0 <= i < xs.len` and `0 <= a <= b <= xs.len`. A range yields a view, or a slice when taken from a slice. |
| `R { x, y }`, `R { f = x }`, `A { x }`, `Dot` | Positional and named construction, variant with fields, fieldless variant. A multiline field list may end in a comma. |
| `R { f: x, y }` | A colon in a named construction lets a bare local stand for the field of the same name. The canonical spelling is `R { f = x, y = y }`. |
| `g { f = x }`, `g { }` | A construction as a function's argument may leave out its type's name where the parameter's declared type is that name: `ui.box { gap = 8 } { … }` is `ui.box ui.Box { gap = 8 } { … }`. The callee's signature tells braces apart there: `{ }` and `{ f = x }` construct where the parameter takes a value and are a block where it takes a fn. The full form writes the name, `@std.ui.Box { gap = 8 }`, so the two are one definition. The short form leaves it out wherever the fields are named, and puts the braces in parentheses after an upper-case name, where `N {` would construct an `N`. Anywhere else a construction names its type (`E008`). |
| `if c then x else y`, `if let v = e then x else y` | A condition takes `bool` or `opt T`. `if let` binds the contents of `Some` in its first branch. `else` is optional in statement position, and may begin the next line. The canonical form writes `then` before a block too: `if c then { … }`. A `{` in place of `then` also ends the condition and begins the first branch when its braces close where the branch ends, before a line's end, a `;`, an `else` or a `}`: `if c { … }` and `if n < MAX { … }` read and render as `if c then { … }` and `if n < MAX then { … }`. Any other `{` in a condition is what it is elsewhere, a construction after an upper-case name or a call's argument in braces, as in `if has xs { x => x > 0 } then …`. |
| `match e { A x y => expr; B => expr }` | An arm per variant, binding payload fields in order, or `_` for those without one (next row). For `opt T` use `Some x` and `None`. Branch values must agree where a value is used. In a `match`, `for` or `while` header a `{` begins the body, so parenthesize a construction there: `match f (R { 1 }) { … }`. |
| `match n { 0 => expr; 1 \| K => expr; _ => expr }` | Match an integer or a named number against integer literals and constants, each typed as the right side of `n == v`. A literal head is not negative (`-1` is an operator on 1); a negative constant is a head. `A \| B` gives one arm several heads that bind no names, values or variants without fields. `_` matches what no other arm does and is the last arm. A match on a number needs `_` (`E012`). On an enum or option, `_` stands for every case without an arm, and needs one to stand for (`E006`). A value or case matched twice is `E006`. |
| `for x in xs { … }`, `for i in lo..hi { … }` | Iterate elements or integers from `lo` inclusive to `hi` exclusive, none when `hi <= lo`. A channel loop receives until closure. |
| `while c { … }`, `loop { … }` | Conditional and unconditional repetition. `break` and `continue` target a loop within the same function or trailing block. |
| `return`, `return x`, `return x, y` | Return the declared results. Inside a trailing block, plain `return` exits the block. `return x from f` exits its lexically enclosing function `f`. |
| `try e` | Unwrap `Some`, or succeed without a value on `true`. `None` and `false` end the cell. |
| `assert c`, `panic msg` | Check a condition at run time, or end the cell with the given bytes. |
| `ref place`, `copy r` | Borrow a writable place, or copy its referenced value. `copy` of a slice or view produces a sized array. |

Every named local must be used within its scope (`E038`). This includes
each name in a destructuring, loop, pattern, receive case or trailing block.
Reassigning a variable alone does not count as using it. Reading it, borrowing
it, writing through its reference, moving it or explicitly dropping it does.
Function parameters and the implicit block parameter `it` may go unused.

Write `_` in a local binding position to leave the value unnamed, as in
`let _, inbox = channel Msg` or `for _ in 0..4 { tick () }`. Each blank
binding evaluates and owns its value for the usual lifetime. It can appear
more than once in a scope and cannot be referenced.

A discarded `bool`, `opt` or value containing a handle is `E013`. Branch on
the result, use `try` when failure should end the cell, or bind the value.
A call returning an ordinary value such as a number or byte array can stand
alone when only its effects matter.

**Operators.** Application binds more tightly than prefix words (`try f x`
means `try (f x)`). Prefix words and unary `!` and `-` bind more tightly
than binary operators. The binary groups below run from tightest to loosest.

```text
* / %
+ -
<< >>
&
^
|
..
== != < <= > >=
&&
||
```

`..` is non-associative. The other binary groups associate left.
Logical operators take booleans. `&&` and `||` short-circuit. Comparisons
take numbers of the same type. Booleans and two values of the same fieldless
`enum#T` also support `==` and `!=`.
Integer arithmetic checks overflow and
division by zero. Integer `/` truncates toward zero and `%` takes the sign
of its left operand: `-7 / 2` is -3 and `-7 % 2` is -1. Numeric type names convert explicitly (`u32 n`, `float x`).
An integer-to-integer conversion ends the cell if the value is outside the
target type’s range.
`byte`, `i8`, `i16`, `i32`, `int`, `u16`, `u32`, and `u64` each truncate
a `float` or `f32` operand toward zero. NaN, either infinity, or a truncated
result outside the destination range ends the cell. For example, `byte 255.75`
gives 255, `u32 (-0.5)` gives zero, and `byte 256.0` ends the cell.
The operand follows the ordinary
literal typing rules. For example, `int (5 / 2 * 2)` gives 4 using integer
division. To evaluate a mixed-literal expression in floating point, give
it a floating-point context, as in `int (float (1 / 0.5))`, or write
`int (1.0 / 0.5)`. Both give 2.

Bitwise operands, including shift counts, must have the same unsigned
type (`byte`, `u16`, `u32`, `u64`). `f & mask != 0` tests `(f & mask) != 0`.
Right shift is logical. Left shift discards bits beyond the width. A count
at least the width fails at run time or during constant folding. Use XOR
with an all-ones mask for complement.

### Units

A unit is a numeric constant named directly after a number. `12ms` is twelve
times the constant `ms`, in the constant's type whatever the context expects.
The compiler folds the product.

```
type Px = int
const px Px = 1

fn margin w Length -> Length = (w - 2 * 1inch) / 2
fn columns w Length, gutter Length -> int = w / (4cm + gutter)
fn main = {
  assert 12.2cm == 122.0mm
  let page = 21cm
  let rule = 2px
  let cache = 64MiB
  print (margin page / 1mm) " mm, " (columns page 5mm) " columns, " (int rule) " px\n"
  print (cache / 1KiB) " KiB, " (1500ms / 1sec) " s\n"
}
```

`Px` and `px` are the program's own. `Length`, `FileSize`, `Duration` and
their units are the prelude's:

| Type | Stored as | Units |
|---|---|---|
| `Duration` | `int` nanoseconds | `ns` `us` `ms` `sec` `minute` `hour` |
| `Length` | `int` nanometres | `nm` `um` `mm` `cm` `m` `km` `inch` `foot` |
| `FileSize` | `int` bytes | `byte` `KiB` `MiB` `GiB` `TiB` |

These are root definitions. A local of the same name hides none of them
after a number. A definition in a namespace may take any of the names and
hides the prelude's there. A standalone text cannot define one (`E006`),
and no top-level namespace can have a lower-case unit's name (`E028`).

- **Name.** The unit follows a decimal integer or a decimal with nothing
  between them. It resolves by the [namespace rule](#namespaces-and-files),
  and no local hides it. A nearer definition of the same name does: write
  `5@ms` for the root's. It may be qualified or absolute, as in `2len.cm`
  and `5@ms`. The qualifier may be a name that `use` bound; a unit of one
  word is never such a name. `0x` always begins a hexadecimal literal, so
  after `0` a unit whose first word begins with `x` needs an `@` or another
  word before it: `0@my.xb` or `0my.xb`. It must name a constant of a
  number (`E010`). A hexadecimal literal takes no unit (`E002`), and
  neither does a count, an enum tag or an alignment. A constant with a
  lower-case name can be named only this way (`E008`), and hides nothing
  anywhere else: with the prelude's unit `byte` in sight, `byte` is still
  the type and the conversion, and a function `m` of an outer namespace is
  still called under a unit `m`.
- **Value.** A unit of an integer type multiplies exactly in decimal. With
  `Length` counting nanometres, `2.54cm` is 25,400,000. A product that is not
  whole, such as `46.2px`, or that exceeds the type is `E010`. So is a
  number before such a unit whose digits exceed 64 bits or 18 decimal
  places. A minus applies to the folded value, so the least value of a
  signed type has no such spelling. A unit of a float type multiplies in
  binary64, as `2.54 * CM` would.
- **Quantities.** Let `Q` name a number of scalar type `T`. `+`, `-`, `%`
  and comparisons take two `Q`. `Q * T`, `T * Q` and `Q / T` give `Q`.
  `Q / Q` gives `T`. `Q * Q` and `T / Q` have no type (`E008`). An operand
  of a product or quotient is expected to be `T`, so a literal there is a
  number: `t / (if c then 2 else 5)` is a `Q` and `10 / t` has no type. A
  literal that is added to a `Q`, compared with one or shares an `if` or
  a `match` with one is that `Q`, there as anywhere: `t / (if c then 2
  else u)` divides by a `Q`. A product or quotient whose values are all
  literals is the named number its place expects, as in
  `const DAY Count = 24 * 60`.
- **In and out.** `n * 1cm` makes a `Length` of an `int`; an `int` is no
  `Length` by being passed or returned as one. `w / 1mm` counts
  millimetres. A `Length` is read as its stored number wherever an `int`
  is wanted, and by `int w`. A division of two
  integer quantities drops the remainder, so scale before dividing:
  `w * permm / 1mm`.

### Points

A point is a named number that says where, and its span the named number
that says how far. `type P = point S` declares `P` with the scalar of `S`,
which must be a named number that is no point (`E008`).

```
fn due deadline MonoTime, now MonoTime -> bool = now >= deadline
fn left deadline MonoTime, now MonoTime -> Duration = deadline - now
fn retry now MonoTime -> MonoTime = now + 250ms
```

| Written | Is |
|---|---|
| `P - P` | `S` |
| `P + S`, `S + P`, `P - S` | `P` |
| `P == P`, `<` and the other comparisons | `bool` |
| Any other operator with a `P` | no type (`E008`) |

So `P + P`, `2 * P`, `-P`, `S - P` and a `P` beside another point's type
are errors, and so is an `S` where a `P` is wanted or a `P` where an `S` is:
a timeout is no deadline.

- **Literals.** An operand of arithmetic is expected to be of `S` wherever
  a `P` is expected of the whole or stands on the other side, and never to
  be the `P`. So a literal beside a `P` in a sum is of `S`: `t + 5` is five
  of the span's step later. Literals beside a span are of the span too,
  where a `P` is wanted as anywhere: `(1 + 1) + d` is an `S` and no `P`.
  Arithmetic of literals alone is, where a `P` is wanted, that `P`, as one
  literal is: `const THIRD P = 5 - 2`. A literal compared with a `P`, or where a `P`
  is wanted, is that `P`: `deadline == 0`, `const START P = 0`. A literal
  that shares an `if` or a `match` with a `P` is that `P` too, so
  `t - (if c then 5 else u)` takes a point away, and with two literal
  arms it takes a span.
- **In and out.** A `P` comes from a function that returns one or from a
  `P` and a span, `START + d`. Two of it leave as their span, `t - START`,
  and one is read as its stored number wherever the scalar is wanted, as
  any named number is. A constant of a `P` is no [unit](#units) (`E010`).

The prelude declares `MonoTime` as a `point Duration`: a reading of the
cell's own clock, whose start is not said. It means something beside
another reading of the same cell, and what a program stores or sends to
another cell is no `MonoTime`. [`monotime ()`](#the-abi-generated) gives one.

### The order of evaluation

Operands, call and `print` arguments, construction fields, result lists,
and the channel and value of `send` evaluate left to right. Fixed-size
values are captured when evaluated. A reference, view or variable-size
operand can retain a place that a later operand changes. These forms have specific evaluation rules.

| Form | Order and effect |
|---|---|
| `xs[i]` | Evaluate `i`, then `xs`. Check against the length at access. |
| `place = e` | For an ordinary fixed-size assignment, evaluate `e`, then locate, check and write `place`. Rules for in-place construction appear below. |
| `push xs v` | Evaluate `v`, then locate the buffer, check room and take the slot. A pushed slice-holding element is built in its slot. |
| `for x in xs` | Take the initial length, read each element on its turn, stop early if the collection becomes shorter than the next index. Appends beyond the initial length are never visited. For a view or `arr n T`, keep the initial address and fixed length. Changing `i` during `for x in rows[i]` over a fixed row leaves the loop on the original row. Storage containing the iterated view, slice or inline array/buffer must remain live throughout. |
| `load T bytes off`, `store bytes off v`, the [atomics](#atomics) | Evaluate offset, then values if present, then bytes. Check bounds just before access. |
| `sendraw ch bytes gift` | Evaluate the channel, then the gift, then the bytes. A gift’s source binding has moved when the bytes are evaluated. |

A construction evaluates its ordinary fixed-size field operands before
any store, even when assigning over its own inputs. When a field takes a
handle from a binding, another operand cannot assign over that binding
before the field is stored (`E027`). This covers writes and takes through a
reference or view, and evaluation of the destination of an assignment or `push`.
A later variable-size field can assign
to the binding once the handle has been stored. A block or choice that moves
its result into a temporary also lets a later operand reinitialize the source
binding. A call takes fixed-size arguments, and records that hold handles, as it
captures them. A spawn holds
the source binding of a captured handle until all arguments have been evaluated.
Zero omitted fields individually. Build variable-size fields and fields holding slices in their
destination after the other operands. A record's `buffer` or `arr` field can
read the record that the construction replaces, unless it holds handles.
So can a field holding slices. In a variable, a field or through a `ref`, it
finds the fields written before it replaced: `t = Two { a = t.b, b = t.a }`
gives both the old `t.b`.
A variable-size `T`, including a
record that holds a slice, becomes `opt T` implicitly only as a field, a
pushed element or an assigned value. As a function's result, a branch's
value or an argument, write `Some v`, a new value that needs no destination
(`E026`).
Conversion to `packed` requires a destination (binding, field, pushed element
or assignment). Bind the result before passing it as an argument (`E026`).

For an in-place assignment that drops handles, a construction of the
destination’s own type can take an old handle among the operands evaluated
before the drop. Anything built after the drop, including a variable-size
field or a wrapped construction, cannot use the old place (`E027`).
For a global or a place within it that requires this drop, build the value
on a temporary first, then locate the place, drop the handles and copy
without intervening user code. A link constructed into the destination
root would move in that copy (`E023`). Set that link after assignment.

Building a value in a buffer element cannot shrink the buffer. If the
destination may have several roots, the check covers every binding as
long-lived. Growing the same buffer while building a pushed slice-holding
element fails at run time.

### Binding and references

A **place** is addressable storage. A **root** is the binding, definition,
static data or temporary that bounds a reference’s lifetime. `let`, `var`
and value parameters copy ordinary values, alias reference values and move
owned handles. Field access and indexing automatically follow references.
`copy r` reads the whole `T` through a `ref T` when used as a value.
Arithmetic requires the value. An immediate view conversion or range of
a fixed array can still borrow the referent. Bind the array first to
make an [independent copy](#typed-mappings).

| Operation | Requirement |
|---|---|
| Modify a binding or its fields/elements | The binding must be a `var` or writable global, or the write must go through a writable reference or view. `let` and value parameters forbid direct mutation, `ref` of the value, and implicit borrowing as `ref T`. A view borrowed from such a collection can still write or take its elements. |
| Pass a `ref T` argument | A writable place is implicitly referenced. |
| Assign to a reference | On a `var` reference, assigning another reference retargets within the original root. Assigning a `T` writes the target. A `let` reference cannot retarget. |
| Bind, store or return a reference | Its root must outlive the destination. A result can borrow a caller-supplied root, static data or a global. A result that can come from several parameters is bounded by all of them. |
| Narrow `opt T` | Testing an immutable name or an immutable field path narrows it in the guarded branch. `assert` narrows it afterwards. A mutable binding, indexed element, path through a reference, or field containing another option requires `if let` or `match`. |

**Shrink.** `push` preserves borrows into a buffer. `trim` empties it.
Replacing a variable-size value can invalidate its interior, as can moving,
dropping or overwriting a Memory handle with a mapped view. The compiler
rejects a shrink with a live borrow into the affected storage (`E022`).

- A shrink through `ref` propagates to every caller. The check distinguishes
  top-level fields of a binding. A nested field counts as its outer field.
  A `var` reference or a reference read from a value can cover the whole
  binding. A call through a block parameter conservatively shrinks every
  `ref` argument that can grow or holds Memory. Shrinking through a block call’s returned value is forbidden.
- A reference that may point to either of two roots protects both. It cannot
  be a link target, shrink its referent, or store another rooted reference
  through it. Storing, passing or incorporating a joined reference protects
  the possible roots through the scope. A reference read from a container
  is bounded by that container and may target any storage it references.
  The same restrictions apply to shrinking or storing through it, including
  through a function result. Taking or overwriting an owned handle through
  such a reference is a shrink. A cursor cannot retarget to it. Reading a
  relative link has a known pool root.
- A borrow in a construction, an earlier operand, an assigned value while locating
  its destination, or a loop’s borrowed collection protects its storage for
  that use. A call protects its arguments through its return, including
  evaluation of later arguments and calls to its block. Thus
  `print xs[0..1] (reset xs)` conflicts with a reset that trims `xs`,
  whereas an earlier scalar copied from `xs[0]` holds no borrow. A function
  cannot store a binding-rooted reference into caller storage through a
  parameter or a block, except as a relative link.
- Storing a reference where no binding tracks it, including inside its own
  root as an ordinary reference, can hold the root until scope exit.
  Moving or dropping a reference-containing binding does not release this
  conservative hold. A channel or Display already evaluated for use later
  in the same operation cannot be moved or dropped by a later operand,
  including overwrite through a reference or a call. For a choice of places,
  protect each possible binding. If a branch’s binding cannot be identified,
  protect every binding as long-lived. The checker does not track such a
  handle overwrite through every reference stored in another aggregate.
- A shrinkable global or persistent root propagates its shrink to callers
  and cannot shrink in a trailing block. A reference into it may be a
  reference binding, argument or direct function result. It cannot be stored
  in another value or global, stored through `ref`, returned by a block or
  coroutine, or joined with a different nonstatic root. Static storage and
  nonshrinking globals can join it. In a program that starts coroutines,
  bindings, arguments and earlier operands cannot hold such a borrow across
  suspension. Borrow again after resumption.

**Scope results.** A block, branch, match arm or select case drops its bindings
at exit. Its value may use a local variable-size value or a borrow into that
value’s data stack until the enclosing statement ends. A borrow into a
fixed-size local or a fixed-size temporary of the inner scope cannot leave.
A join protects all possible stacks and fails if any target could be such a
local. A copied fixed-size choice or call result has its own statement
temporary. A slice of that temporary cannot be bound beyond the statement.

A record containing references, or a reference read out of it, cannot leave
a scope through a binding local to that scope, even when the record came
from an outer option or variant. Use the record inside the arm, unwrap with
`try`, or carry the reference directly in `opt ref T`. An ordinary reference
bound by the pattern retains its original root. [Scope examples](../lang/test/err_scope_value.g)

A block's parameter of a type variable, as in `body (fn T)`, may hold
references that its caller was given. When it does, the block may use it or
return it whole, but cannot store it outside the block, since what it refers
to may end before that place does. Store an index or a field without references instead.
[Generic block examples](../lang/test/err_given.g)

**Mapped records.** In `type Mapped = rec mem cap Memory, bytes view byte in mem`,
the `in` field must be a record view and name an earlier `cap Memory` field.
A construction moves a bound handle into `mem` and a view rooted in that
same binding into `bytes`. Other bindings borrowing that handle become
unusable. A view already held elsewhere prevents the move. Neither field can
be replaced or mutably referenced after construction. The view travels with
the owning record. A borrow read from `bytes` is rooted in the record and
expires on move, drop or replacement. The record can be returned or stored,
but cannot be a message or persistent root. [Mapped record example](../lang/test/build_in.g)

### Scrubbed native calls

A `scrub fn` takes one or more `ref`, `view` or `slice` parameters and
returns `bool`. It can write a result through a caller-provided view or
reference. On every normal return, the cell erases the retired native
stack frames of the function and all its callees. The generated entry
checks the fixed stack limits and preserves the caller's live frame.
The compiler rejects a call tree that suspends, starts a task or uses a
growable data stack. A scrubbed function runs through an ordinary call.
`scrub` is contextual before `fn`.

Borrowed inputs and outputs belong to the caller. Use `erasebytes` on a
writable byte view when those bytes reach the end of their lifetime.
Persistent storage, registers and values explicitly written outside the
call have separate lifetimes. [AArch64 stack constraints](https://github.com/ARM-software/abi-aa/blob/main/aapcs64/aapcs64.rst#the-stack)

### Raw code

The parser accepts `raw fn`, `asm "…" operands`, `at address T` and the
global attributes `align` and `section`. A program that reaches any of these forms is
`E031`. The EL0 runtime uses C and assembly for counter reads, memory
barriers, the call to Bedrock (cell/task.h) and entry at a fixed address.

### The ABI, generated

In the calls below, `bytes` has type `str` for reads and `view byte` for writes.
Offsets, sizes and buffer indices are `int`. The operands `m` and `d` denote
`cap Memory` and `cap Display`, respectively. Type arguments are written directly
after the builtin name. Numeric opcodes, rights, record layouts and limits
are defined by the [cell ABI](../cell/sys.h). Channel, task and cell operations
are specified in [section 4](#4-concurrency-coroutines-in-a-cell-cells-across-cores).

**Declarations.** The prelude declares each root builtin whose signature G can
write, as a function without a body and with a comment:

```text
-- The monotonic clock.
fn monotime -> MonoTime
```

`lang list src` lists them with the root namespace, `lang show src monotime`
prints one, and `lang find src monotime --refs` lists its callers. The compiler's
own table types the call. A declaration that states a different signature
is `E008`. A prelude that declares one builtin and omits another is `E032`.
A tree whose prelude declares none still has every root builtin. There `monotime`
gives an `int` when the prelude has no `MonoTime`. A prelude’s `MonoTime`
must be a [point](#points) stored as an `int` (`E008`). A check or build of
a program or a tree reports these. Reading a tree, or a `put` into a
session, does not, so a prelude can gain its declarations one at a time.

A root builtin declaration is an entry of the prelude. A definition in a
namespace still hides the builtin there, and `@monotime` names no definition.
Ordinary files and the graph's prelude reject an unrecognized bodyless
function (`E032`). A duplicate definition in the prelude is `E006` and a
top-level namespace with a declared builtin's name is `E028`.

A [stored namespaced declaration](source.md#when-the-language-changes)
can outlive its implementation. It keeps its name and signature for
binding and editing. Checking it, a caller that reaches it or the whole
tree reports `E032`. Only the compiler's builtin table supplies behavior.

To upgrade a stored tree whose prelude still names retired builtins, export
`main` and each open session you want to keep with the previous build.
The retired declarations cause `E032` even when personal code calls only
`exit`. Update the exported prelude and its callers, then import with the
new build. [Source-graph upgrade procedure](source.md#7-the-mirror)

If the tree already uses the current device bindings and its prelude lacks
only `memread`, `memwrite`, `yield` and `recordhashstep`, copy those four
declarations from `src/prelude.g` into the working ref and commit the edit.
For a historical commit with that prelude, export a G source copy with
`lang graph STORE export COMMIT DIR --source`, add the declarations to
`DIR/prelude.g` and build the directory.
The matching compiler can build the original revision directly.

Device bindings are bodyless functions in `std.display`, `std.input` and
`std.clipboard.device`, and the [atomics](#atomics) are in `std.atomic`.
They resolve, render and travel with a program like
ordinary namespace definitions. The declarations describe the value
parameters and result. Calls to `std.display.info`, `std.display.frames`
and `std.input.events` supply the result's record type `T` first, and
`std.atomic.load` its integer type.

A declaration's signature reads the prelude alone. A standalone text's own
`type T` is not the `T` of `fn send ch wchan T, v T -> bool`. A caller of
`monotime` depends on the prelude's `MonoTime` as if it named it, so a
program [shared by hash](source.md) carries that type.

The prelude declares the byte form of `map`. Its typed forms take the same
handle. The other root builtins that take a type or any number of arguments
have no declaration. These include `print`, `channel`, `decode`, `load`,
`push`, `trim`, `drop`, `clone`,
`commit`, `prog`, `newobj`, `openobj`, `moveobj`, `objref`, the
empty values `arr` and `buffer`, and the numeric conversions.

| Call | Result | Effect |
|---|---|---|
| `nop ()` | `int` | Returns the slot result, zero. Reading it makes the call synchronous. |
| `write bytes` | none | Write a `str` to the console. |
| `print args…` | none | Statement. Evaluate up to 32 arguments, format numbers, booleans and bytes in order with no implicit separator or newline, and flush. A suspension inside an argument precedes all output. |
| `exit code` | never returns | End this cell with the given `int` status. |
| `monotime ()` | `MonoTime` | The monotonic clock: a reading of the cell’s own clock, whose start is not said. Subtract two readings for the `Duration` between them. Add a `Duration` to one for a deadline. |
| `cpuTicks ()`, `cpuHz ()` | `int` | Architectural counter and its frequency, both read from registers. |
| `memcreate size` | `opt cap Memory` | Create a zeroed object. Size is a positive whole number of pages up to `SYS_MEMORY_SIZE_MAX`. Invalid size or exhausted memory, share or slots yields `None`. |
| `memsize m` | `int` | Byte size of the Memory object. Queries the held capability without mapping the object. An invalid handle returns a negative Bedrock error. |
| `memread m off dst` / `memwrite m off src` | `bool` | Copy up to 65,536 bytes at a byte offset using READ or WRITE rights. These calls consume no mapping addresses. A rejected copy leaves the destination intact. |
| `map m` | `opt view byte` | Borrow the object's bytes with the handle's permissions. A write through a READ clone faults. |
| `map T m` | `opt view T` | Borrow the whole object as writable [plain elements](#typed-mappings). Requires READ and WRITE. Failure gives `None`. |
| `map slice T m` | `slice T` | Borrow the same elements read-only. Requires READ. Failure gives an empty slice. |
| `std.mailbox.split T port` | `wchan T, rchan T` | Consume a native Mailbox carrying protocol `T`. Use `arr byte` for byte messages. For a receive-only grant, discard the writer. Both views share one capability until the last drop. See [forwarding](#channels-across-cells). |
| `std.mailbox.share writer bytes memory` | `int` | Submit raw bytes and a READ-only Memory clone through a native Mailbox writer of any protocol type. The caller retains the Memory. Returns a send sequence, zero for delivery or a negative Bedrock error. As with `sendraw`, the receiver checks the wire format. |
| `walltime ()` | `int` | Unix wall time in nanoseconds from Bedrock. |
| `randombytes dst` | `bool` | Fill a writable byte view of length 1 through 256 with cryptographic random bytes from the kernel. Failure leaves the destination untouched. |
| `sendraw ch bytes gift` | `bool` | Send bytes on a cross-cell channel. Pass `None`, a Memory gift with READ, DUPLICATE and TRANSFER, or a channel's sending handle. The receiver gets a clone of the Memory with those three rights. Failure to clone ends the sending cell. The gift binding moves and a Memory's original mapping stays valid. A sending handle moves as in a typed message and is dropped when nothing was sent, so a message of a C peer's protocol can bring the place its answer goes to. Its channel's values must be able to cross cells, as a typed message's handle's must (`E025`, `E029`). The receiver takes it as the `opt wchan T` field of the message's type. Pass the handle bare: an `opt wchan T` is no `opt cap Any`. A closed direction, full peer queue, failed device write, empty message to a port, or a handle Bedrock will not carry returns `false`. A raw send that needs another pending slot also returns `false` when the cell has used all 128. |
| `std.mailbox.offer control header` | `int, opt cap Mailbox` | Offer a fresh bidirectional Channel to a C peer on the cross-cell byte control channel. The header is sent verbatim with one SEND + RECV attachment. Zero means success. The caller keeps the counted local endpoint. A negative Bedrock status identifies a refusal. |
| `std.mailbox.packets port` | `wchan arr byte, rchan std.mailbox.Packet` | Open a duplex Mailbox for byte writes and counted reads of raw messages with an optional Memory attachment. Each packet has a byte count, the checked gift, and storage for up to 4000 bytes. Both directions share the original capability. |
| `std.mailbox.valid input` | `bool` | Watch a typed receiver for malformed input. A malformed message interrupts a receive with `None` after buffered values. While the fault is pending, further input is discarded. Returns false and clears a pending fault. |
| `std.mailbox.post ch value` | `bool` | Submit a typed message without waiting. Returns true if delivered, buffered or pending with Bedrock. The value moves on success and is dropped on refusal. |
| `std.mailbox.prefetch input count` | `bool` | Request up to `count` byte messages (1–16) on a cross-cell reader. Reads already in progress on this reader finish first. A batch requires room for every message. The runtime grows the reader’s stash from a separate 64 KiB pool. The sole nondelegable reader of a device port can reserve future arrivals when imported without outstanding credit. Other readers poll the messages already queued and can find zero. Returns false for an invalid request, a closed or local reader, insufficient space, or a poll refused because another handle owns the pending demand. |
| `std.mailbox.submit writer bytes` | `int` | Submit bytes to a cross-cell writer and return Bedrock’s send sequence or error. A positive sequence identifies a pending send. |
| `std.mailbox.submit_many writer bytes width results` | `bool` | Submit consecutive messages in order. The writable result view has one entry per message (1–16), each message is 1–4,000 bytes, and the input length must equal `width * results.len`. Each entry gets the same sequence or error as a single submit, including entries after a refused send. A local writer, a writer already marked closed, or an invalid shape returns false and leaves results untouched. A closure reported by Bedrock appears in the corresponding result. |
| `decode T bytes` | `opt T` | Copy and validate a fixed-size value or a record with a slice tail. Both must be flat and handle-free. Invalid size or contents gives `None`. |
| `encode v` | `arr byte` | Copy the representation of a flat, handle-free value into a sized byte array. |
| `load T bytes off` | `T` | Read a number of type `T` from a `str` at byte offset `off`. |
| `store bytes off v` | none | Write a fixed-size flat handle-free value to a `view byte`. Check bounds and links, then issue `dmb ish` before copying bytes. `load` also checks bounds. |
| `std.blit dst src` | none | Copy a `str` into a `view byte` of the same length. Different lengths end the cell before copying. Overlap within one array or mapping works in either direction. Keep distinct mappings of the same bytes disjoint. This bulk copy has no publication barrier. |
| `std.space.write space block bytes` | `int` | Borrow the sole live unmapped Space grant with READ and WRITE. Replace consecutive whole 2 MiB blocks starting at `block` and synchronously commit the Space. Return the generation or a negative error. On failure drop the last grant to abandon any pending edits. |
| `std.space.read space block dst` | `int` | Borrow an unmapped Space grant. Copy a prefix of the specified committed block into `dst` (1 byte through 2 MiB). Return the block count at that revision, or a negative error with `dst` unchanged. |
| `std.binary_cache.read digest` | `int, opt cap Memory` | Read a [cached executable](store.md#the-binary-cache) up to 4 MiB from the caller’s default store by its 32-byte SHA-256. Return the exact length and a frozen READ and DUPLICATE handle, or a negative error and `None`. The caller checks the expected program interface. |
| `std.binary_cache.assets binary size catalog length` | `int` | Check a frozen executable's asset manifest. Return zero for no assets. Otherwise check the supplied public catalog of exactly `length` bytes and all required blob IDs, returning the slot count or a negative error. |
| `recordmount space` | `int` | Consume a `cap Space` with READ, WRITE and DUPLICATE, and select its plain KV as the private record index before first use. Return zero on success or a negative error. A refused grant leaves the selected archive unchanged. |
| `recordstage size` | `int` | Create one unpublished, zero-filled child of the selected archive. Positive sizes up to 512 MiB. The default archive is the cell's named single-writer store. Persistent roots use a separate program. |
| `recordedit slot off bytes` | `int` | Write to one of 34 independent private edits (slots 0–33). Large offsets leave zero-filled gaps. A checkpoint failure marks the edit failed. |
| `recordeditread slot off dst` | `int` | Read an existing range of a private edit. Returns zero on success or a negative error. |
| `recordadopt slot size` | `int` | Make the edit the current stage at a positive logical size covering all bytes written (within the recorded extent manifest and available storage). A shorter size returns a bounds error and leaves the edit available. Zero discards the edit and retries any deferred retirement in that slot. Read, hash and finish use the ordinary stage API. |
| `recordwrite off bytes` | `int` | Copy bytes into the unpublished stage at a checked offset. Returns zero or a negative error. |
| `recordread key off dst` | `int` | Copy a checked range from the stage (empty key) or a retained record (32-byte key). Returns the logical record length or a negative space/KV error. |
| `recordhash key off size` | `int, arr 32 byte` | SHA-256 of a checked range, with the same length/error result as `recordread`. Reads retained bytes through bounded committed snapshots. |
| `recordhashstep slot key off size state` | `int` | Hash up to 2 MiB of the range per call. Use a private edit slot and empty key, or slot −1 and a retained key. Start with 40 zero bytes and keep the source and range fixed between calls. Returns cumulative bytes hashed or a negative error. At completion the first 32 state bytes hold the digest. |
| `recordpublish key` | `int` | Publish the private stage and its index entry with an ordinary local commit. A 32-byte key selects the record. |
| `recordfinish key` | `int` | Empty key discards the stage. With no stage it waits until everything this cell published to its archive is durable. A new 32-byte key synchronously publishes the child and index entry, returning the generation. A duplicate or storage failure drops the stage and returns a negative error. |
| `recordretry enable` | `int` | Return the previous mode. A nonzero mode preserves a refused stage or checkpoint and reports disk admission as −9. Restore the mode before yielding. Repeat with mode zero for ordinary terminal cleanup. |
| `recorddrop key` | `int` | Synchronously retire the selected record owner and its extent tree. A live grant returns Busy. The key reads as missing after success and can be sealed again. |
| `recordgrant key` | `int, opt cap Space` | A capability to the Space of the retained record with the 32-byte key, for another cell to map: READ and TRANSFER alone. With it, the record's size, negative for a record kept as extents. With `None`, a negative space/KV error. |
| `recordmap space size` | `int, str` | Map the record that `space` names, as `recordgrant` gave it with `size`: its bytes from byte 64 on, read-only, each 2 MiB block loaded at its first read and shared with every cell that maps it. Nothing is copied. The call consumes the capability and the bytes stay mapped until the cell ends. Zero and the bytes, or a negative error and none: no run of free windows that long for a record kept in one Space, or of addresses for one kept as extents, no object left for such a record's extent ids, a record with an extent never written, or a Space that is not the record `size` says. Reading a block the store cannot verify, or one of an extent Bedrock will not open, ends the cell. |
| `std.crypto.aes rounds block` | `arr 16 byte` | AES encryption with the FIPS 197 expanded key in round order. A schedule other than 176 or 240 bytes or a block other than 16 bytes ends the cell. |
| `std.crypto.ghashmul xhi xlo hhi hlo` | `arr 2 u64` | GHASH field product (NIST SP 800-38D, Algorithm 1). Inputs and output use the high word first, with its top bit representing the constant coefficient. |
| `sha256 bytes` | `arr 32 byte` | SHA-256 of a `str`. |
| `std.display.info T d` | `opt T` | Read mode and last frame from a Display into a fixed-size flat, handle-free 40-byte `T` with the layout of `sys_display_info`. Refusal gives `None`. |
| `std.atomic.load T bytes off` | `T` | Read an integer of type `T` from a `str` in one [atomic](#atomics) step. |
| `std.atomic.store bytes off v` | none | Write the integer `v` to a `view byte` in one atomic step. |
| `std.atomic.add bytes off v`, `std.atomic.swap bytes off v` | `T` | Add `v` to the integer at `off`, wrapping, or write `v` over it, in one atomic step. Give the value that was there. |
| `std.atomic.cas bytes off old new` | `bool` | Write `new` only if the integer at `off` is `old`, in one atomic step. Say whether it did. |
| `std.atomic.fence ()` | none | Order every access before it before every access after it, as the atomics are ordered. |
| `std.clipboard.device.open (ref device)` | `opt wchan arr byte, opt rchan arr byte` | Open one binary protocol session on a `cap Clipboard`. Both directional ends inherit the grant’s delegation rights. On refusal both are `None`. |
| `std.display.map d k` | `opt view byte` | Map display buffer 0 or 1, rooted in the Display. Repeated mapping returns the same view. Invalid index, kind or insufficient rights gives `None`. |
| `std.display.present d k` | `opt int` | Present a buffer and return its frame number. Also gives `None` while a previous present is outstanding. |
| `std.display.frames T` | `rchan T` | Presentations that reached the screen. `T` has the frame event layout, three `u64` fields for frame number, time shown and period (24 bytes). |
| `std.instance.spaces instance label` | `int, opt cap Space, opt cap Space` | Only the first cell with Instance WRITE can open a labelled heap and default store. Returns zero and both grants or an error and neither. |
| `std.instance.open_boot instance header target` | `int` | Open the selection with its retained assets into an empty `opt cap prog T`. Return zero or a negative error. |
| `std.instance.start_program instance label program budget heap data argument` | `int, u64, opt cell` | [Start independently](#independent-starts) by borrowing a `cap prog T`. |
| `std.instance.start0 instance label binary size assets budget heap data` | `int, u64, opt cell` | Start a parameterless program with its own budget and Spaces. |
| `std.instance.group0 instance label binary size assets budget heap data` | `int, u64, opt cell` | Native G. [Start a scoped parameterless program](#independent-starts) with the same grants as `start0`. |
| `std.instance.finish owner` | `opt std.instance.Completion` | Native G. Borrow a scoped launch’s Cell and take its root code and abnormal descendant count together. |
| `std.instance.start instance label binary size assets budget heap data argument` | `int, u64, opt cell` | With Instance WRITE, [start an independent program](#independent-starts). Returns the index, incarnation and owning Cell or a negative error, zero and `None`. |
| `std.instance.stop instance index incarnation` | `int` | With Instance WRITE, request termination of that exact incarnation. Returns zero or a negative error. A zero or stale incarnation is refused. |
| `std.instance.changes ()` | `rchan bool` | One coalesced wake for [armed inspection](m6.md#observing-the-live-cell-list). Also carries the raw replicator’s [Space changes](kvr.md#discover-committed-stores). |
| `std.instance.inspect instance what which offset page` | `int` | With READ, fill a mutable byte view in cell RAM according to the selector in `cell/sys.h`. CELLS, CAPS and SPACES return record counts, DISPLAY returns rows, and LOG returns bytes. Refusal returns a Bedrock error. |
| `std.input.write input records` | `int` | With WRITE, submit up to 64 consecutive 240-byte input records in cell RAM. Return the accepted count or a Bedrock error. |
| `std.input.events T` | `rchan T` | Input events while the cell holds an Input capability with READ. `T` has the 240-byte `sys_input` layout. |

`std.display.frames` and `std.input.events` each require one type per program and return handles to
a cell-lifetime channel initialized before entry. Overflow drops the oldest
record. Frame capacity is `SYS_CQ_ENTRIES`. Input capacity is `SYS_INPUT_QUEUE`,
including pointer moves, so a burst of moves can displace a button or key.

`print` uses the prelude’s page-sized buffer, issuing one `WRITE` per page of
output. A sequence of string literals can become one literal write. Eligible
consecutive system calls with unused results can share one flush. A loop
consisting only of such calls without view arguments can flush after the loop.
Literal writes can be queued. Data-stack bytes pass through a RAM page for
`WRITE`. Counted arrays, literals and mapped objects can be written directly.
A failed generated check reports the function and statement, then traps.

#### Typed mappings

A plain element is a number (including a named number), a fixed array
of plain elements or a nonempty record of plain fields. Every bit pattern
must be valid. A boolean, enum, option, handle, link, reference, slice,
view, buffer or variable-size array anywhere inside is refused (`E025`).
The stride is the ordinary little-endian G layout size, including internal
and trailing padding. Padding has no specified value. The mapping starts
on a page boundary and the stride preserves natural alignment. A partial
last element fails the whole mapping. Count, index and range bounds are
in elements.

All forms borrow the handle. Dropping, overwriting, lending or moving it invalidates
the mapping under the [ordinary borrow rules](#binding-and-references).
Each call asks Bedrock, which reuses the window for that handle.
Window or mapping-count exhaustion fails the call. A page-table allocation
past the cell's RAM share ends the cell. Checking rights and stride can
fail after the window is installed. The handle keeps that window.
Rights travel with the handle at run time. Ask for a slice to read a clone
or a received handle of unknown writability. Memory objects are nonempty,
so a zero length always means failure for this form.

```
fn main = {
  let m = try memcreate 4096
  let pixels = try map u32 m
  pixels[7] = 42
  let reader = clone m
  let row = map slice u32 reader
  assert row.len == 1024
  for pixel in row[7..8] { assert pixel == 42 }
}
```

An aligned numeric element or field is read once per evaluation. A
same-width aligned scalar write is indivisible with respect to that read.
The compiler captures the load in a temporary before any check, including
when the value supplies an index, shift count or divisor. A second expression
can see a later write. Bind the value once to check and use it across
expressions. A borrow keeps following the original storage.

A whole record or fixed array copied by value can mix parts of different
writes. A view of `copy r` or a range such as `(copy r)[0..4]` still
borrows the original fixed array. Bind the value before lending a view
of a private copy.

```
fn fill a view byte = { a[0] = 5 }
fn main = {
  let m = try memcreate 4096
  let rows = try map arr 8 byte m
  let r = ref rows[0]
  let local = copy r
  fill local
  assert local[0] == 5 && rows[0][0] == 0
  fill (copy r)
  assert rows[0][0] == 5
}
```

Neither a composite assignment nor a bulk copy
is atomic. Overlapping accesses of different widths have no whole-value
guarantee. All these accesses are unordered. Use [`std.atomic`](#atomics)
on a byte mapping for publication, fences and read-modify-write. Keep
writers off data a reader needs stable until the reader is done.

#### Atomics

The atomics of `std.atomic` read and write an integer (`int`, `byte`, `i8`
to `i32`, `u16` to `u64`) in bytes that more than one party may access at
once, such as a mapped Memory object that another cell reads. Each is one sequentially
consistent step, the order of Go's `sync/atomic`: every cell sees all
atomics and fences in one order that agrees with each cell's program order.
The address, the start of the bytes plus the offset, must be a multiple of
the integer's size, which the processor requires: a mapped object starts on
a page, so there an offset that is a multiple of the size is enough. An
access out of bounds or misaligned ends the cell. A float or a record, or a
reference to an integer, is refused (`E008`): use `store` and `load` with an
atomic as the flag that publishes it.

## 3) Memory: data stacks, roots and persistence

### Data stacks

A fixed-size local normally lives in a native call frame or coroutine frame.
A sized value (`arr T`, `packed E` or an aggregate containing one) and a
growable value (`buffer T` or an aggregate containing one) need storage sized
at run time. Each live variable-size local, copied argument and temporary
has one data stack. A destination built in place takes its stack before
evaluation of its initializer. The caller owns a variable-size result.
The C path copies it out. Native G can [take over the returned stack](stacks.md#5-which-stack-a-value-takes)
when the destination is empty. Fixed-size globals occupy static storage.
Variable-size globals and globals owning slice elements have dedicated
data stacks. Persistent roots occupy separate storage.

The caller decides once where a variable-size argument lies. The callee uses
it there. The caller lends its own value if nothing can change it while the
call lasts. That holds for a new value, and for a
local or a field of one if no block is passed and every reference or view
among the other arguments visibly names something else. A `var` also needs a
result of fixed size. The caller copies any other argument once every operand
has run: a global, an element, what a reference reaches, or a choice between
places.

The caller also copies any argument but a new value if the callee writes that
parameter through a view. The copy covers both reasons, and lasts until the
enclosing statement ends. `main`, a function that
`spawn` also starts and one that a global's initializer calls copy all their
variable-size parameters onto stacks of their own instead.

A stack holds one value at its base. The value’s length determines its end.
`push xs v` appends in place and returns `ref T` to the element, or a slice
borrow for `buffer slice T`. `trim xs` empties either buffer. On a volatile
data stack it releases pages beyond the header.
Replacing the whole buffer can shrink it.
A counted buffer fails with `buffer full` when an append exceeds capacity.

A value takes the lowest free stack when it is made and gives it back when
its lifetime ends, a binding at the end of its scope and a temporary at the
end of its statement or later in the same function. Leaving by `return`, `break` or
`continue` does the same. A borrow keeps its source's stack. The rule is the
same in `main`, in a function it calls and in a coroutine. Calling, waiting
and `spawn coro` take no stack of their own. `spawn coro` takes one for each
variable-size argument. A task keeps the storage of its result until an
`await` takes it or the task is dropped. Canceling a coroutine ends no
lifetime by itself.

| Resource | Limit and failure |
|---|---|
| Data stacks | 64 per cell. Making a value when all 64 hold one ends the cell with the function and statement, as in `f64:1 all 64 data stacks hold a value`. That can follow visible effects. More than 64 globals on stacks, or more than 64 values live at once in one function, is `E026`. |
| Stack address | Stack `k` starts at 1 TiB + `k` × 4 GiB. Each stack occupies 2 GiB followed by a 2 GiB unmapped guard. |
| Backing pages | Growth faults on first use. The runtime handles the fault on an alternate stack and requests cell RAM, up to 1 MiB per sequential grant. Invalid access or refusal ends the cell. |
| Persistent address space | Bit 47 separates volatile storage from persistent mappings. Persistent object addresses can change at each start. |

The RAM region starts at 1 GiB and the 256 GiB Memory window at 512 GiB.
The mapping and page reclamation rules are defined in [Data stacks](stacks.md).

### Links

A `link T` field stores an offset relative to the field’s own address.
Reading it yields `ref T`. Assigning a reference requires a target in the
same array or pool, with one statically known root. Zero denotes `None` for
`opt link T` and is invalid for a bare link. A target at the field itself
or outside the signed 32-bit offset range fails at run time.

```
type Node = rec key int, next opt link Node

fn main = {
  var pool = buffer Node
  let first = push pool Node { key = 1 }
  let second = push pool Node { key = 2 }
  first.next = second
  if let n = first.next then print n.key "\n"
}
```

Links survive relocation of a **whole** self-contained value. A field,
variant payload or array element can point outside itself. A construction
taking a link into a pool must be stored in that pool. A part containing
links cannot be copied into a destination, pushed, sent or returned as an
independent value. Function results containing links must be whole.

The checker marks copies whose links may refer outside the copied storage
as **pinned** (`E023`). This includes copies by binding, iteration, pattern,
parameter or trailing block, a branch yielding a part, and `copy` through a
reference whose target may be a part. A direct reference to a whole local
binding permits a whole-value copy. From a pinned copy one can read ordinary
fields, but cannot follow its links, store or forward the copy, or pass a
reference to it to a callee. The restriction follows fields, elements and
derived references, including `push` results and retargeted cursors.

Binding results separately keeps each restriction independent. For example,
in `let _, r = { pool[0], ref pool[1] }` the copy of the first node leaves
`r` free to follow the second node's links. Storing the results together,
as in `let held = Some ({ pool[0], ref pool[1] })`, pins the whole value.
After `let _, r = try held`, the restriction applies to every result that
can reach links, including `r`. [Link cases](../lang/test/err_link.g)

### Slices

`slice T` is read-only. `T` must be fixed-size and contain no slice,
reference, link, handle or owned object field. Read `s.len`, `s[i]` and
`s[a..b]`. An element cannot be written, referenced or passed to a `ref`
parameter (`E014`).
There is no `ref slice T`, slice equality or implicit conversion to a
writable view or array.

- **Borrow.** A slice local or parameter borrows its elements. An array,
  buffer or view coerces to a slice where one is expected. Reading a slice
  field or element borrows from its holder. A borrow from a temporary such
  as `(try recv rx).text` lasts through the enclosing statement. To keep
  it longer, bind the record first, then borrow its field. A range of a
  slice is another slice. Short elements are copied as needed to avoid
  borrowing a temporary header. `copy s` makes an independent `arr T`. A
  string literal borrows static read-only bytes and needs no data stack.
- **Owner.** A fixed-size record, `arr n T` or uncounted `buffer T` may own
  slices. Several slice fields can coexist. Records containing slices and
  a variable-size field, enums, `packed`, `arr T` and counted buffers
  cannot themselves contain slices (`E026`). An `opt R` can own the
  slices of a fixed-layout record `R`. Both `recv` and `decode` return
  this option. A persistent root can own a slice directly or use any of
  these owning layouts.
- **Header.** All slice headers occupy 16 bytes, aligned to 8. A last byte
  below 16 gives the element count when the elements fit in the preceding
  15 bytes, with unused bytes zero. Sixteen zero bytes denote empty. A
  long header stores a count in seven bytes. Its first eight bytes give
  an offset from this header for owned elements (last byte `0x40`) or an
  address for borrowed elements (`0x80`).
- **Backing storage.** A data-stack holder starts eight bytes after the
  stack base. Those eight bytes track the end of its appended elements.
  Long slice data follow fixed records and counted arrays. In a volatile growable
  buffer, records occupy the first GiB and long slice data grow from the
  second GiB. Exceeding either region fails. Nested holders append to the
  outermost holder’s storage.
- **Replacement and copy.** Replacing a slice field appends its new elements.
  Old elements remain valid for outstanding borrows. Replacing an entire
  fixed record or counted array preserves these borrows as well. Replacing
  or trimming a whole buffer is a shrink. Copying a holder to a binding,
  parameter, result or buffer element copies only its live elements and
  adjusts offsets. Slice ownership alone never pins a copy.

The borrow below remains valid when its field is replaced. Copying the
holder preserves the replacement as an independent value.

```
type Label = rec text str

fn main = {
  var label = Label { text = "the original label" }
  let old = label.text
  label.text = "replacement"
  let saved = label
  print old " / " saved.text "\n"
}
```

### Messages are flat

A message type must be **flat**. It can contain relative links and permitted
handles. A fixed-layout record can own slices. A bare slice, a `ref` or
a `view` would carry a borrow outside its holder and is refused. The message
representation and declared depth determine whether a
[Channel can cross cells](#channels-across-cells).
A transferable Channel uses these rules even within one cell.

| Data being transferred | Permitted representation |
|---|---|
| Fixed-size message | Naturally aligned C layout. A handle is an eight-byte slot at a statically known offset. Handles may occur in records, counted arrays and optional slots. They cannot occur within a variant, uncounted array, buffer or packed payload. |
| Record containing slices | Fixed record followed by its live out-of-line elements, as described below. |
| Variable-size cross-cell message | `arr T` with fixed-size, handle-free elements. The payload is the elements alone. Its byte length determines the count. A C byte payload is `arr byte`. Other variable-size types cannot cross (`E029`). |
| Capability attachments | `wchan T` and `rchan T` for transferable `T`, `cap Memory`, `cap Display`, `cap Input`, `cap Clipboard`, `cap Instance`, `cap Space`, `cap Mailbox`, `cap prog T`, `cap prog0` and `cell`. `task`, `cap Any` and raw `cap Channel` stay in their cell. |
| Encoded or stored bytes | Flat and handle-free. `encode` and `decode` support slice records. `store` requires a fixed-size type without a slice tail. A byte sequence carries no capability rights. |

For a record containing slices, visit the fixed fields in declaration order,
counted arrays in index order and present option payloads. Each slice of at
most 15 **bytes** stays inline with its element count. Each longer slice has
tag `0x40`, a seven-byte element count, and an eight-byte offset from its own
header to the start of its elements. Append those elements to the payload
at the next eight-byte boundary, with zero padding before them. The payload
ends at the last live byte. The fixed record, padding and elements together
must fit `SYS_MSG_MAX`. If the live tail would exceed this limit,
the send completes with `false`.
Encoding an oversized record ends the cell with a diagnostic.

The reader checks the form, count, offset, padding and element values before
taking any borrow. `decode` returns `None` on malformed input. Typed receipt
discards the bad message and continues waiting. A successful result owns the
fixed record and its live elements on the receiver’s data stack. Reading a
slice borrows from that holder for its G lifetime, across further receives
and reuse of the sender’s storage, input bytes or queue slot.

```mermaid
flowchart LR
  H["Sender's record"] --> P["Fixed record and live elements"]
  P --> V{"Valid payload?"}
  V -->|yes| R["Receiver's holder"]
  R --> S["Slice borrowed from the holder"]
  V -->|no| D["None on decode, discard on receipt"]
```

The compiler describes each handle’s offset and kind. Sending puts present
handles into MOVE or [LEND](#lending-memory-and-display) attachments in descriptor order and zeros their payload slots.
Receiving matches the attachment count to the descriptor and reconstructs
the fields. A C peer uses `sys_cap_slot` for optional capabilities, with the
presence tag set. A type descriptor can contain up to 16 capability fields.
A message on a transferable Channel can carry at most `SYS_MSG_MAX`
(4,000) bytes and `SYS_MSG_CAPS` (8) attachments. Capability kind and
rights supplied by a peer are not independently discoverable. The operation
using the handle enforces its actual rights.

`decode` and cross-cell receipt validate an aligned, private copy so a
writer cannot change the checked bytes. Check size/framing, booleans, tags,
lengths, and each link. A link must land exactly on a value of its target
type within the message. Valid targets include the root value, a record
field, a counted-array element, a live counted-buffer element, and a present
option payload. The same check applies within elements of a sized array
message. Interior bytes, inactive elements and enum payloads are invalid
targets, including the currently selected variant. Malformed incoming
messages and their attachments are discarded and counted.

For a type that can cross cells, `send` (including local channels), every
evaluated `select` send value, `spawn` arguments, `encode` and `store` check
outgoing links. Sending an invalid link ends the sending cell at the
statement. A local-only message has no wire validation. Fixed-size persistent
roots use the same value checks.

### Persistent roots

`persist name T` declares state private to a named cell instance. `T` must
have a zero value, contain no borrow or handle at any depth, and fit the
storage limits. An explicitly tagged enum inside it is an `enum#u32`. Links must stay within the root. The key is the definition’s
name relative to the entry function’s namespace, or its full name if outside
that namespace. For `apps.paint.main`, `apps.paint.settings.brush` has key
`settings.brush`. Own-table keys are at most 510 bytes and must be unique within that table
(`E033`). Changing the key creates a distinct root and leaves the old entry
intact.

A cell’s default store contains its table in tree root 0. Init reopens
the same store for the same label. Other starters supply their chosen
store. Programs with persistent roots request a single writer
(`SYS_BINARY_ONE_WRITER`). For these programs Bedrock discounts
the incoming WRITE on a direct start and the replicator’s other WRITE
grants. A remaining WRITE in a table or queued message causes the start
to return `SYS_E_BUSY`. A named spawn gets its own table. Each cell reads
the program roots declared in its own table before global initializers.
An unnamed worker skips opening them.

`persist name T in shared` declares a root in a table supplied at spawn.
Here `shared` is a storage namespace and the key is the bare word `name`.
Keys must be unique within each storage namespace. The same key can occur
in the cell's own table and in a bound table.

`spawn cell reader "chess" out in shared` binds the parent's own table to
`shared` for that child. Multiple names can follow `in`, separated by
spaces. Each must occur once and be required by the child. The binary can
declare up to 31 such names of up to 64 bytes each. The child's entry,
its calls and its global initializers determine which names it needs.
A missing binding gives `chess needs shared`. A reachable `commit` of a
bound root gives `chess writes shared` even on a conditional path. Both
are build errors (`E030`), which name the first store in alphabetical
order. A direct start supplies no bindings.

At startup all bound names read one snapshot of the parent's committed
table. Fixed-size entries are copied and checked. Object entries are
opened through the snapshot capability and their committed values are
copied into private working spaces, subject to the mapping and transaction
limits. Startup maps through the last byte of the committed value, even
when a trim has left the storage object larger. Compatible older object layouts are converted in that copy.
Startup checks that the table generation still matches after copying
objects. A racing commit can refuse startup. Local edits in the child
affect its working copy. Later commits by the parent appear in a later
child's snapshot. Startup drops the binding before reporting CELL_READY.

After masking the executable blob flag, the binary declares its
namespace access with zero (no roots), `SYS_BINARY_ONE_WRITER` (writable
default table), or an aligned address of a namespace header. Each entry
has 32-bit read and write masks. Bit zero names the default table. The
external names follow the rows in slot order. Bedrock checks the
private executable's entry before moving spawn arguments. For a binding,
the parent's original table must grant READ, DUPLICATE and TRANSFER.
The child receives a snapshot-only handle, separate from its message
arguments. [Binary header and boot ABI](../cell/sys.h)

| Root type | Start and ordinary access | Commit |
|---|---|---|
| Fixed-size | Read and validate the table entry into static storage. Missing entry or tombstone gives the zero value. | Validate the entire value, including links, and write it with its schema. Replicas merge entries independently by clock. A running cell sees a remote update on its next start unless it commits a newer value first. |
| Slice or fixed-layout holder of slices | Load the fixed headers and live elements onto a data stack. Missing entry or tombstone gives the zero value. | Pack the fixed layout and live out-of-line elements in the same order as a slice message. The whole entry replicates. |
| Variable-size | The table entry names a locally owned space object. Open it through the table and map the value in place. If there is no entry, create an empty object and publish its entry and object together without `SYNC`. | Write the entry and commit its object in the same transaction as the table. The object’s blocks stay local. Its identifier can replicate. |

`commit a b` is a statement taking one or more whole persistent roots by
name, separated by spaces. It validates entry values and object slice extents before
writing, writes all named entries at one clock and commits the table and
named spaces in one transaction with `SYNC`. Return means durable. Failure
ends the cell. Uncommitted changes, including object growth, are lost at the
next start. `trim` of a persistent buffer sets its length to zero and retains
its allocated blocks.

An entry records its version, kind, padded schema and schema hash. Schemas
are bounded to 4,096 bytes and 64 levels. An entry value, including its
packed slice elements and padding, must fit together with its padded schema
in 1,048,495 bytes. An oversized commit reports the root and the combined
byte count before opening the table writer. Object roots have a 64-byte object
header identifying the schema and owning table, followed by schema and aligned
value. A missing local object normally ends startup, including a forked
table pointing at an object owned by the original. A fork without an entry
creates its own object. A read-only table cannot create one. A newly created
object whose first transaction does not publish it is reclaimed. The exact
formats are the stored-data contract. [Root entries](store.md#a-persistent-roots-entry) · [Root schemas](store.md#a-persistent-roots-schema) · [Root objects](store.md#a-persistent-roots-object)

**Object growth and validation.** Up to 32 object roots share the 1,792
space slots left by the default store, in separate runs with guard space.
Touches fault in 2 MiB blocks. A write beyond the mapped part grows the
space as needed. The start checks the entry, object header, owning table,
schema and value extent against the object and its run. For a buffer that
owns slices, the first region holds rows and the second holds long slice
elements. Reopen and commit validate that each live extent is disjoint and check its tag, count
and element values. Commit records discarded element bytes, excluding alignment
padding. Ordinary equal-schema objects load on demand. An invalid link left by trimming can therefore survive in an
object. The store checks block integrity on load.

```mermaid
flowchart LR
  H["Working slice headers"] --> E["Entry commit packs live elements"]
  E --> R["Replicated table entry"]
  B["Object buffer rows"] --> S["Long elements in the same run"]
  S --> D["Commit counts allocated minus live element bytes"]
```

A growth fault ends the cell if it exceeds the run, the 2,048-block Space
limit, the cell’s 2,048 windows or available memory or storage. Bedrock can
evict live writes before commit. The Space keeps pending changes until
commit, discard or last live close. A Space's dirty blocks and
staged discards together cannot exceed 1,024 blocks across holders.

### A type that changed

A persistent type retains its meaning. At every nesting level a record or
variant may append fields, and an enum may append variants. Existing fields
and variants retain their names, order, types and any explicit tags, with
one checked type upgrade. A stored `int` can become a fieldless `enum#u32`
if every live value is between 0 and 0xFFFFFFFF inclusive and equals a
declared tag. The reader checks the signed value before narrowing. During
an object rewrite, a link's destination must have the same schema as its
declared target. Two G types with identical stored structure have the same
schema. Fixed-size entries also pass the running program's typed value
check. An unused field may be
marked `deprecated`. Type names, namespaces of types and `deprecated` do
not enter the schema. Field and variant names and counted collection sizes
do. Compatibility is checked at startup. The in-memory root always has the
running program’s layout. A root must retain its storage kind. For example,
adding the first payload to a fieldless `packed E` changes a root of that
type from a fixed-size entry to a variable-size object. Startup refuses
that change and preserves the entry.

| Stored form | Action at start |
|---|---|
| Same schema | Open in place for an object or validate and load an entry. |
| Entry lacks fields | Convert known fields by position and supply the zero value for appended fields. |
| Entry has fields or variants absent from the program | Read the known fields and retain the union schema and unknown data in a runtime Memory object for the next commit. An active unknown variant, or a known link into an unknown field, cannot be represented. |
| Object in an earlier compatible form | Measure and convert the entire value into a new object before mapping roots. Match growing tails to each other and fixed fields by position. Check source lengths and links, turn a dangling optional link into `None`, and reject a dangling bare link. Publish the new entry with the new object atomically. The same commit retires the previous cell-created object. Pre-3c allocations remain on their first rewrite. The rewrite must fit the mapping and transaction limits before commit. |
| Object in a later form, or any incompatible change | End startup with the root, path and reason. Leave the stored entry intact. |

For an entry with unknown data, `commit` overlays known fields onto the
retained value. Counted-buffer and slice elements retain unknown fields by position. An
appended `str` or `slice T` starts empty.
Removed elements and unknown payloads under a changed enum or option tag
are zeroed. If a retained link would dangle, the commit fails before writing.
A whole-record copy preserves deprecated fields. A new named construction
zeros them.

**Development start.** The starter can request `discard` (`SYS_CELL_DISCARD`,
inherited by spawned cells). An incompatible root starts at zero or with a
new empty object. This includes an unreadable but recognized form, a missing
local object, a value the program cannot represent and a conversion that
exceeds combined schema, entry or mapping limits. The warning gives UTC
time, source location, type, root and reason. The G compiler gives the
root's full name as the location, which `lang show` finds, and the C path
gives the file and line. The entry changes only when the root commits.
Corrupt data, unrecognized versions or kinds, an unreadable table, and
failure to open a present equal-schema object still end startup.
[Start options](running.md#choose-a-run)

An explicit G commit accepts at most 16 retirements, including the old
objects of discarded roots. Exceeding the limit ends the cell before
publication. Every named root retains its preceding durable value.

### Owned object fields

A persistent document can contain `obj T` fields. Each field is empty
initially. `newobj draft.cover value` creates a child initialized from
`value` and stages its id in the field. `openobj draft.cover` returns
`opt opened T`, with `None` for an empty field. A nonempty field whose
child is unavailable reports an error. Each child admits one writable handle
at a time. Opening it again before that handle drops reports an error. Use `let h = try openobj draft.cover`
and `let cover = objref h` to borrow a writable `ref T`. The open handle
moves and drops like other local handles. A reference borrowed from it must
end before its handle drops or moves out of reach.

`moveobj draft.cover saved.cover` transfers the id and empties the source.
Copying a field or a record holding one is a compile error. Commit both
documents to publish a transfer between roots. Replacing an occupied
field retires its former child in the same durable commit. An already-open
handle can still read that child. Payloads can be fixed-size or growing
persistent values. Owned fields belong in the document. A payload that
itself contains an owned field is refused. Bound read-only roots cannot
open writable children. A borrow from a replaced child remains valid
until its handle drops. Later writes through that handle have no owner
through which to commit.

The table remains the store owner when a field moves between roots.
Committing an unrelated root leaves the move or replacement pending.
A commit can publish up to 64 spaces, including the table, and retire
up to 16 children or replaced root objects. A new child displaced before
its first commit can be reclaimed on last close. Compatible child schemas
are converted on open and published with the document.

In a program with owned fields, children share half the non-table mapping
slots. A growing child reserves at least 32 blocks and a guard for growth.
Of the cell's 64 growing-run descriptors, at most 32 can be permanent
document roots. Dropping the handle releases its mappings. The pending
transaction retains the Space handle until commit.
[Stored field and recovery rules](store.md#a-persistent-fields-object) · [Restart test](../tests/objfields.py)

## 4) Concurrency: coroutines in a cell, cells across cores

### Coroutines

`spawn` is followed by one of three kind words, which say what it starts:
`spawn coro f args` a coroutine of this cell, `spawn cell f args` a cell of
this program and `spawn prog f end` a cell of another program (below, and
[Cells](#cells)). `coro`, `cell` and `prog` are kind words only directly
after `spawn`, so `cell` stays a type and `prog f` an expression. A
`spawn` without a kind word is `E001`, and so is `go`, a reserved word.

`spawn coro f args` starts a coroutine and returns its task. `await t` yields `opt T`
for a task returning `T`, or `bool` for one with no result. `await a, b`
waits in order. A task has one awaiter. After the first successful await
frees its frame, another await yields `None` or `false`. A direct call to a
suspending function runs inside its caller. `spawn coro` also accepts a
function that never suspends.

`yield ()` polls incoming events once and places the current coroutine at
the end of the ready queue.

The suspension points are `yield`, `await`, `recv`, `send`, `spawn cell`,
`spawn prog`, `select` without
`default`, `for` over a channel and calls that transitively suspend,
`std.time.sleep` among them. A
function’s signature does not declare suspension. Each coroutine runs on one
vCPU until it suspends or returns. Its frame contains the resume point,
fixed-size values and the record of the data stacks its values hold.
Variable-size arguments are copied when it starts. Every value can live
across suspension. `await` [takes over a variable-size result](stacks.md#5-which-stack-a-value-takes)
and each variable-size field of a result tuple. Native G copies one only
to save the option or to assign it to an existing variable. The C backend
copies it before releasing the producer’s stacks. A receiver can forward
the tuple through another coroutine. Its buffers keep their contents when
the producer’s other stacks are reused.

A free stack keeps its pages for the next value that takes it. While the
cell waits, Bedrock can reclaim them for another allocation in the same RAM
share, and those a live value has not claimed. A value or borrow carried
out of its scope stays protected while the enclosing statement uses it. A
choice of several possible roots can keep multiple buffers through that
use. Explicit `trim` releases the tail immediately.
[Data-stack mappings](stacks.md#7-the-bedrock-boundary)

`spawn coro` cannot take a block or an argument borrowing a local, parameter,
temporary or shrinkable global (`E021`), including an implicit `ref`
argument. Give the coroutine a value copy or move a handle to it.
Cancellation can outlive the scope that started it.

```
fn twice x int -> int = x * 2

fn main = {
  let t = spawn coro twice 21
  print (try await t) "\n"
}
```

### Handles

Capabilities, channel ends, tasks, cells and values containing them have
single owners. Assignment to another binding, passing by value, returning,
storing and sending transfer ownership. A moved or dropped binding is
unusable (`E027`). Scope exit drops remaining owned values in reverse
binding order. `drop h` drops a named local that owns handles early. Overwriting a place
drops the handles it held. If an operand leaves its form with `return`, `break`
or `continue`, the values that the form's earlier operands own are dropped,
whether or not they had a name.

| Operation | Ownership effect |
|---|---|
| `send tx v`, `recv rx`, `await t`, `map m`, display operations, `select` channel and Cell operands | Use the bound handle in place. The sent value moves its handles except those explicitly lent. |
| `clone tx`, `clone rx` | New holder of the same channel side. |
| `clone m` on `cap Memory` | Requires READ and DUPLICATE. The clone has both rights and retains TRANSFER if `m` has it. The byte form faults on a write. A typed writable map returns `None` and `map slice T m` gives read-only access. If Bedrock refuses the clone, the cell ends with `clone failed`. |
| Move or drop Memory | Invalidates borrows of the mapping. A function may return the handle it mapped. A Memory gift of `sendraw` keeps the mapping, and an `in` field can carry a view with its handle. |
| Move a writable optional field or element | **Take** the value and write `None` in its place. Binding, passing, sending, `if let` and `match` can take. Ordinary parts cannot be moved out separately. |
| Drop a task | Cancel its coroutine. Drop an unawaited result and its handles when disposed. |
| Drop a `cell` | Stop the cell if it is still running. Give up any untaken result. |

Only channel ends and Memory capabilities support `clone`.

A take requires a writable part of a `var` or a place reached through a
writable reference. A narrowed handle in an immutable option field can be
used in place. Moving out of a global, copying a handle-containing value
with `copy`, and iterating by value over elements containing handles are
forbidden. An outer binding cannot move inside a loop or trailing block.
A move in any branch counts as a move after the choice.

A handle borrowed for an operation must have an owner that can drop it.
Reading a field from an unbound handle-containing temporary, mapping or
cloning its handle, or awaiting its task can be `E013`. Bind the value
first. A choice of outer places can lend the selected place when its
storage is followed (variable-size or containing Memory). A `match` that
takes its scrutinee moves the selected value. All possible source bindings
are considered moved afterward. A `match` takes when an arm binds a
handle, or when its scrutinee holds one and is no binding, field or
element, under `try` or not: a call's result, a construction or a
choice. `_` takes nothing, so in a `match` that takes,
a variant whose fields hold a handle, or `Some` of one, has an arm of its
own (`E013`).

Dropping a task withdraws a waiting ordinary Channel operation before
another coroutine can poll it. A completed operation is irrevocable.
A send completes when the message enters the declared buffer or a
receiver accepts it. A poll can accept a waiting sender, even at depth
zero. If cancellation wins, the sender gets `false`, its message can
never arrive and its moved values are disposed of once. If acceptance
wins, the sender gets `true` even if it has yet to resume. A canceled
waiting receive returns `None`. Any message already taken by its cell
remains that cell's responsibility. Explicit asynchronous submissions
such as `std.mailbox.submit` have their own lifetime.

Canceling is cooperative. In a canceled coroutine `recv`, `send` and
task or Cell `await` complete when ready, otherwise return `None` or `false` without
waiting. A `select` has no cancellation result and continues to wait, to
its [`until`](#timers) case's deadline when it has one. So a canceled
coroutine whose loop only sleeps does not learn of it and runs on.
The coroutine runs until it returns. Children started by it are born
canceled. Dropping its remaining tasks propagates cancellation.

### Lending Memory and Display

In an ordinary `send`, write `lend m` for a local or value parameter
that owns a `cap Memory` or `cap Display`. It can be the message itself, as in
`send tx (lend m)`, or a field of the message being constructed,
including inside `Some`. It cannot be saved, passed to a function,
sent by `select` or given to a spawn. Other handles in the same message
move as usual. Even on a local channel the entire message must meet
the [cross-cell rules](#messages-are-flat) and the channel depth must
fit Bedrock's limit of 16.

```
type Job = rec pixels cap Memory, lo int, hi int

fn fill rx rchan Job = {
  let job = try recv rx
  let p = try map u32 job.pixels
  for i in job.lo..job.hi { p[i] = u32 i }
}

fn main = {
  let tx, rx = channel Job
  let _ = try spawn cell fill rx
  let m = try memcreate 4096
  let lo = 8
  let hi = 10
  try send tx Job { pixels: lend m, lo, hi }
  await m
  assert (try map u32 m)[9] == 9
}
```

Lending requires the same freedom from live borrows as moving (`E022`).
End the scope of any view of `m` first. Once evaluated, `lend m` reserves
the binding. Later operands cannot use it. After the send, only
`await m` or `drop m` is allowed (`E027`). Leaving scope also drops it.
A possible loan on any branch reserves the binding after the choice.
An outer binding must leave a loop iteration, including a break or
continue, in the loan state it entered with. A trailing block can lend
only its own bindings.

Bedrock revokes the lender's mappings on acceptance. The receiver gets
the same access to the whole object, without DUPLICATE or TRANSFER.
Only Memory supports cloning.
A READ clone stays read-only. An attempted clone ends the borrowing cell
and a send on any transferable Channel that tries to move or lend the
grant fails. A refused move drops the grant. A refused loan leaves the
original handle with the sender, subject to `await` as usual.
Other handles to the object keep their mappings, so ordinary shared
access rules still apply. A cell can have 32 loans out at once.

`await m` has no result. It waits for this handle alone, even in a
canceled coroutine. The other coroutines keep running. Dropping the
grant, borrower exit and disposal of an undelivered message all return
the handle. Map it again after the wait. Dropping the original binding
or ending the lending cell abandons the claim and leaves the grant valid
until release.

Use `await m` even after `send` gives `false`. If Bedrock refused the
message, the wait completes immediately, as it does for a skipped send
or a return already dispatched. Withdrawing a pending loan prevents a
future borrower. Its return event may still be on the way. An accepted
loan remains with its borrower until release.
Return alone says nothing about the work performed. For a result, send
a reply writer with the loan and receive the answer separately.

```mermaid
sequenceDiagram
    participant A as Lender
    participant S as Bedrock
    participant B as Worker
    A->>S: send Job with lend m
    S->>B: Job with access to pixels
    Note over A: await m parks this coroutine
    B->>B: Invert pixels through map u32
    B->>S: Drop grant or exit
    S->>A: RETURNED with original handle
    A->>A: Map m again
```

[The Display supervisor](../src/tests/display_lend.g) lends a Display and
scene Memory in one message. A child reports its first frame after
`std.display.frames` delivers the matching presentation. The first child
releases both grants and keeps running. The second faults after reporting
its frame, with both grants still live. The supervisor awaits that Cell
first. Before restarting, wait for the Cell and `await` each loan
separately. Remap the buffers in the new owner.

[Loan protocol](mailbox.md#5-handle-rights-moves-and-loans) ·
[Worker and failure cases](../src/tests/lend.g) ·
[Timing comparison](measurements/memory-lending.md)

### Channels

`channel T` returns `wchan T, rchan T` for a rendezvous. `channel T n`
buffers up to `n` messages. The depth is a literal or constant from 1 to
65,535, subject to available storage. Messages are copied. Each value
is delivered once, in order from each sender, subject to the cross-cell
delivery rules below. No order is promised between values sent on
different channels. Endpoints close by holder count.

| Form | Completion |
|---|---|
| `send tx v -> bool` | A receiver takes the value or it enters the declared buffer. `false` on cancellation before acceptance, closure or [terminal refusal](#channels-across-cells). An undelivered value drops moves and releases loans. |
| `recv rx -> opt T` | `Some v` when a value arrives. After the last writer drops, drain buffered values, then return `None`. Dropping the last reader discards buffered values and drops their handles. |
| `for v in rx { … }`, `for var v in rx { … }` | Receive until `None`. Both forms own each message. The second binds it directly in writable storage so its optional handles can be taken in place. |
| `select { recv rx message => e; send tx x ok => e; await child code => e; until t => e; default => e }` | Choose the first operation that can complete, in source order. Otherwise run `default` if present, or suspend. The chosen arm supplies the value in expression position. |

A receive binds the ordinary `opt T`. Every message gives `Some v`, including
an empty array and a message whose value is itself `None`. After the buffer
drains and the last writer drops, the result is `None`. A send binds the
ordinary `bool`, true on acceptance and false on closure or terminal
refusal. An empty open receive or a send waiting for room or a taker
cannot win yet. Both operations require a binding. Write `_` to discard
the result or use `try` in the body when success is required.

A case can use an `opt rchan T`, an `opt wchan T`, an `opt cell` or an `opt MonoTime`.
`None` disables that case. `Some` uses its contents in place. A closed
endpoint stays ready, so a loop should exit, replace the endpoint or
set it to `None`. With every case disabled and no default, the coroutine
sleeps indefinitely under the ordinary deadlock rules. Cancellation
leaves a pending choice intact.

Evaluate operands once in source order before choosing. Skip the value
of a disabled send entirely. A possible move still counts statically.
When skipped, the original binding keeps its handles for scope cleanup
and a writable optional field keeps its value. Every enabled send
prepares its offer even if an earlier case wins. A failed or losing
offer drops its handles exactly once. A retry reuses the same offers.

Home's model can finish a request just before it exits.

```mermaid
flowchart LR
  M[Model] -->|Done| Q[Buffered Channel]
  Q -->|Some Done| H[Home records the answer]
  H -->|Next receive after drain| N[None]
  N --> F[Fail unanswered requests]
  F --> I[Set the model reader to None]
```

A local rendezvous copies from the sender’s stable storage directly to the
receiver. A transferable Channel reserves one complete admissible value
per declared slot. A short value cannot consume room from the next slot.
Locally buffered arrays reserve space for the length and 4,000 payload
bytes. A local-only variable-size queue retains its shared allowance
of 1 KiB per slot. Its value must fit the available bytes and count.
A cell has 128 coroutines at once (including entry), 152 Channel headers
and 64 KiB for ordinary local buffers and stashed deliveries.
The first direct buffered Channel for transferable variable-size
messages reserves a separate 64 KiB from the cell’s RAM pool for
whole slots.
The cell reuses that storage for its lifetime. This keeps a depth-16
array queue from crowding out a later local-only queue. A transferable
queue whose buffer does not fit its arena starts in Bedrock.
Programs that receive Input events reserve an additional 256 entries
for that queue (62 KiB including entry headers). Exhaustion ends the
cell. Native G runs the entry on the cell's machine stack. Each coroutine
[takes a machine stack](../lang/native/coro.c) of the size that the
[compiler](../src/sys/compiler/program.g) finds its function needs, with
everything it calls. The stack of a coroutine that ended is kept for the
next one of the same size. The C backend keeps
a frame of the root's size for reuse by that root. RAM refused for a
stack or frame ends the cell. Native task and Channel records lie in
[tables that grow](../lang/native/table.h) and are kept for reuse, lowest
free index first. The counts above still bound them. The
[native runtime plan](cells_plan.md#capacity-inside-one-cell)
removes those counts while preserving declared queue depths and the
separate limits on data stacks.

### Channels across cells

A Channel is **transferable** if its message has a
[wire layout](#messages-are-flat), its fixed part fits `SYS_MSG_MAX`
(4,000 bytes) and its depth is at most `SYS_CHANNEL_DEPTH` (16).
Otherwise both ends must stay in the cell. Local-only Channels use
the same G operations and keep their declared depth. A fresh loan
requires Bedrock, so a local-only Channel refuses it. A transferable
Channel refuses a message carrying a local-only endpoint.

**Admission happens at the original send.** Check the actual payload
and count only present attachments, at most eight, including endpoints.
A byte array of length 4,000 fits. Its local count is outside the
payload. A record includes its padding and live slice tail. Refuse
a borrowed grant, the Channel’s own reader (even a clone), or
a capability that cannot transfer. A distinct clone of the writer
can go when its rights allow. These refusals are terminal even on a
full queue or a rendezvous with no waiting receiver. Earlier accepted
messages stay accepted.

```mermaid
flowchart TD
    S[Offer on a transferable Channel] --> A{Admissible value and rights?}
    A -->|no| F[Return false and dispose of moves once]
    A -->|yes| R{Receiver or free declared slot?}
    R -->|yes| T[Accept irrevocably]
    R -->|no| W[Wait or continue selection]
```

A Channel keeps its queue for its lifetime. The compiler may use a
direct queue when both ends stay in the cell and local admission
preserves the same rights and ownership. It chooses Bedrock for
transferable pairs whose uses are uncertain, including pairs that may
carry borrowed grants or imported endpoints. Passing a handle never
inspects or moves queued values or changes a pending operation.

A Bedrock Channel has its declared depth and a counted reader before
the first operation. Exhausting Channel capacity at creation ends the
cell. For a single imported end or one side of a pair the cell made,
all local holders of that side share one capability. Passing the last
holder transfers it. If other holders remain, the runtime first tries
to clone it. For an imported end with TRANSFER but no DUPLICATE, a
successful send transfers the original and closes the remaining local
handles for that end.
Dropping the last local handle drops that side’s capability. A Bedrock
channel costs the program group two Bedrock entries and one
[mailbox reservation](mailbox.md#pooled-records-and-progress), about 69 KiB.
A pending send still receives its completion after the capability moves.

The runtime imports the entry argument before global initializers can
poll. A prefilled reader keeps its FIFO. Pass the owned handles to helpers
and `clone` for additional users. The runtime retains no extra owner.
An unnamed `_` binding still holds its side to the end of its scope.

The two views returned by `std.mailbox.split` or `std.mailbox.packets`
share **one** capability. The reader cannot be forwarded. Forwarding the
writer requires a clone with SEND and DELEGATE
(DUPLICATE and TRANSFER), even if the reader has been dropped. If cloning
fails, the transfer is refused and the shared capability stays in place.
To give another cell the reader or both directions, move the intact
`cap Mailbox` and open it there. If a waiting message carries a reader,
its values stay queued until a holder requests them. Discarding the
outer message drops the reader. If it was the last one, Bedrock
discards the queued values and releases their attachments too.

- **Delivery.** A cross-cell send completes when buffered or when the
  receiving **cell** takes the value. Completion says the value was
  accepted and no more: the cell that took it may be passing it on, and
  only an answer says the program it was meant for has it.
  [Channels between machines](concurrency.md#61-channels-between-machines)
  The pending message stays visible to polls until withdrawal. Bedrock
  settles acceptance, close and withdrawal under the same lock. A receiver
  normally requests one message per parked coroutine. When the runtime
  finds two reader records for the same endpoint in a cell, it lets existing
  requests drain, then shares one blocking request across those records.
  This limit stays with each record even after the other reader drops.
  A byte-stream reader may also prefetch a bounded batch with
  `std.mailbox.prefetch`. Canceling a receive or losing a `select` case
  removes unused demand beyond what the remaining readers share.
  Messages already accepted by the cell wait locally for a reader.
  Acquiring a raw `cap Mailbox` requests nothing. Messages stay queued
  through forwarding until a reader [supplies demand](concurrency.md#receiving-on-a-channel).
  Moving a reader retires its unused pulls. Already accepted messages
  stay in the receiving cell. Dropping its last reader releases unread
  deliveries and their grants.
- **Limits.** Cross-cell depth is at most `SYS_CHANNEL_DEPTH` (16). Buffered
  and pending sends together occupy at most 16 slots. Another send waits
  for room: its coroutine parks, Bedrock says when a slot is free,
  and the cell’s parked senders send in the order they parked. A sender
  canceled while it waits for room has sent nothing. `send` gives `false`
  on closure, insufficient room to prepare a channel or its capability,
  a disallowed handle transfer, an empty payload to a port, a full
  clipboard or network device, or a send that needs a new pending slot when the cell has used
  all 128. A full byte-stream port supports the same wait for room.
  A pending `sendraw` counts even after it returns. A request for a
  room notification can outlive a canceled coroutine. It holds no value.
  `try send` ends the sender with the reason. A sender that must
  not wait for its peer, as a service that tells a client, writes the send
  as a `select` case beside a `default`: it goes only if it completes at
  once.
- **Select.** A send case succeeds when the Channel accepts its
  value immediately. A buffered Channel needs space within its depth.
  A rendezvous needs a receiving cell that can take the message now.
  A free pending slot alone cannot satisfy either case. An inadmissible
  offer on any transferable Channel wins with `false`. A blocking
  `select` keeps the value and its handles while it waits. A wake to
  retry a send runs the cases again in source order, with the original
  operands and deadline. Another sender may have gone first. A closed send
  wins with `false` and a drained closed receive with `None`. When another case
  wins, even a late wake cannot send the losing value. As for a local
  `select`, canceling the task leaves the choice pending.
  A losing case can leave a wake request on a handle the cell keeps.
  When all 128 pending slots are in use, blocking send cases that
  need a new request share a wake for the next free slot. They retry
  their choices then, even if another Channel freed the slot. Until
  then the other cases and deadline still apply. Even with `default`, a send
  asks for ROOM to distinguish temporary pressure from a terminal
  refusal. A receive before another case or in a choice with `default`
  checks the completion queue and asks Bedrock once if it needs a message. An empty poll leaves earlier
  receive requests in place, including requests on another handle for
  the same endpoint. [Mailbox protocol](mailbox.md#3-sending-depth-pending-sends-taken)
- **A send and the receive after it.** A send whose next step is a
  `recv` on a local `rchan` of fixed-size values rides with that receive:
  the statement after the send begins with the `recv`, reading only
  integer or bool literals and locals before it, or the send ends the
  body of `for v in r` where neither `v` nor a binding of the body holds
  a handle, `v` is of a fixed size, and no buffer of the turn gives its
  stack back at the turn's end. A reader record that has shared its
  endpoint with another reader record in the cell always requests the
  receive separately. Otherwise, when the send crosses cells, the
  receive would wait (its channel crosses, is open, holds nothing that
  arrived, has no other receiver waiting, and the message moves no
  channel end whose release would close or drop something in this cell,
  other than the sending end of the receive's own channel), and nothing else in the cell would run or
  reach Bedrock first (no coroutine ready, the completion queue
  empty, no spawn waiting, the sender
  not canceled), the send, the receive's request and the `WAIT` go to
  Bedrock together, the `WAIT` no later than the soonest deadline a
  `select` waits until ([Timers](#timers)). Bedrock makes the request
  only if the send completes immediately. The request and reply can then
  cost each cell one exit. A refused send returns at once. For a pending
  send the coroutine waits for completion or withdrawal and requests its
  reply when it reaches `recv`.
  The native compiler finds the same receive in its SSA
  (`src/sys/compiler/ssa/follow.g`): every step from the accepted send to
  it is a computation or an access to the function's own frame. Its
  runtime (`lang/native/coro.c`, `transmit`) sends a message that carries
  capabilities by itself.
- **Completion queue.** The scheduler dispatches ordinary events in order.
  A probing `select` can receive the first message directly after older
  readers, even when there is no room to stash it. Without a receiver,
  a message waits if there is no room to stash it or import its handles.
  Child starts and ends, loan returns and send completions can pass it.
  A waiting reader on another handle can also take its own messages
  and closure in order. Each can wake a reader, as can a
  [deadline](#timers). The scheduler reads the queue head
  before dispatch and [waits for it to change](m3.md#2-waiting-and-waking)
  or for the earliest deadline. An arrival during the scan ends the wait
  immediately. If the queue is full, the scheduler can hold the oldest
  message in one reusable pool page to free a slot. It retries that message
  first. If the slot fills with another ordinary event before the reader
  can run, or no completion or deadline can wake a reader, the cell ends
  with a diagnostic. Two read ends of the same
  Bedrock channel imported independently have separate local records.
  A message can wait in one while a coroutine waits on the other.

See the [mailbox protocol](mailbox.md) for endpoint credits, queue events,
rights and capability transfer.

### Cells

`spawn cell f args` starts a cell from this binary at `f`, suspends until startup
completes, and returns `opt cell`. `f` has no result or block parameters.
Its parameters must be fixed-size transferable message types. The first
message carries the argument record and its moved handles. The child opens
its roots when named, verifies and imports the first message, runs its
global initializers and signals `CELL_READY` before executing `f`. Returning from `f` ends the cell
with status 0. Globals and ordinary memory are private to each cell.
A passed Memory capability grants access to the same object with its rights.

For either kind of spawn, `await child` borrows the Cell and returns
`opt int`. The first successful wait gives `Some code`. Exit codes are
0–255. External stop gives `std.cell.STOPPED` (−1) and a fault gives
`std.cell.FAULTED` (−2). Further waits give `None`. When several
coroutines borrow the same global, only one gets the code. Dropping
the handle or transferring it to another cell wakes borrowers of the
old handle with `None`. A canceled wait that would block gives `None` and
leaves the result available.
Use `await a, b` to wait in order.

A `select` case `await child code => …` binds the same result. Only a
winning case takes it. As with a closed Channel, disable a spent case
with `None` or leave the loop. A pending choice survives cancellation.
[The Cell test](../src/tests/cell_wait.g) races two children against a
deadline and waits on the remaining child later. [The timer example](../src/tests/timer.g)
gives up on a slow worker by dropping it after a deadline.

The result follows the unique handle through moves, even when the child
ended before the move. Dropping the handle gives up the result and
requests a stop if still running. To wait for shutdown, ask the child
to quit while retaining its handle. A Channel may close earlier or later.
[Delivery and ownership](mailbox.md#6-cell_fork-and-the-cell-object)

A local system root can begin its body with `bedrock digest`. This
declaration requires a program entry and a string literal or
string constant containing the 64 lowercase hexadecimal digits of the
Bedrock binary's SHA-256. The all-zero digest is reserved for a program with
no declaration. The checked build records the requirement. A staged
[offline root](system.md#two-handoffs-and-one-confirmation) receives the
value `Startup` where `type Startup = rec ready wchan int`.
It sends 1 on the writer to report readiness.
A root using C init takes a `wchan int` and sends 1
directly. Before that it may [request desktop services](source.md#8-init-and-the-root-function)
on the same endpoint. Its G children use ordinary program spawns. [Local G boot](running.md#boot-a-local-g-system)

`binary DIGEST` takes a named string constant containing a nonzero
SHA-256 in 64 lowercase hexadecimal digits. It gives an `arr 32 byte`
with those 32 bytes and records a content dependency of this executable.
The digest travels with the source closure. A C service needs a
[bootstrap grant](source.md#8-init-and-the-root-function) for its duplex
channel and data label. It has no G program trailer for ordinary child spawn.

`spawn prog` starts a cell of another program. The target is a function,
a code identity or a prepared program capability. Write `spawn prog quiet ()`
for a parameterless entry and `spawn prog worker input` for an entry
with one argument. An optional name precedes the argument and bindings
follow it, as in `spawn prog p "reader" inbox in shared`.

A prepared start borrows the target while evaluating the argument
and submitting one admission. The argument may suspend. Moving or
overwriting the borrowed target in that expression is `E027`.
Success and refusal both leave the target usable. The child acquires
its own hold before the caller can drop the Program.

```
fn twice inbox rchan cap prog0 -> opt cell, opt cell = {
  let p = try recv inbox
  let first = spawn prog p ()
  let second = spawn prog p ()
  drop p
  return first, second
}
```

The caller evaluates the argument once and gives it up on the spawn.
The child receives that value even if another coroutine changes the source.
For a development start by code identity, init prepares the declared
children before starting the caller. A caller started from pushed bytes
has no such set: init prepares each child when it spawns it. The spawn
returns `None` if no program has the identity. Use a prepared program
capability for a dynamic choice.
The same reader-taking worker can run with `spawn coro worker input`,
`spawn cell worker input` or `spawn prog worker input`.
A record needs no dedicated Channel. Its attachments move in field order
under the [Channel rules](#channels-across-cells). The 4,000-byte payload
includes any live slice tails. At most eight attachments may be present.
The recipient owns the value as an ordinary parameter.
Its bound namespaces read the spawner’s committed table.
It signals startup after opening its roots and running its initializers.

For a function's name such as `spawn prog reader.main writer in shared`, the
compiler checks the target’s naming and binding requirements while building
the caller. Bedrock reads a supplied Program directly or looks up a
bare code hash. It checks the entry argument by structure and matches
the supplied names against the target’s main entry. Each external read needs one binding.
A program spawn returns `None` and drops the moved argument on transfer
refusal or a final `SYS_E_INVALID`, `SYS_E_RIGHTS`, `SYS_E_FULL` or `SYS_E_BUSY`. This includes a
repeated or unused binding, a commit to an external namespace, an
unavailable program, an argument type mismatch, a refused name, or a new
program heap whose supplied owner is still uncommitted.
A program spawn uses the target's namespace word when an implicit
name is needed. Targets spawned by the same parent under the same word
can successively write the same child table, including when the program value
arrived as data and the caller supplied no bindings. A caller can give the
target an explicit word to select its table. A function which can itself
spawn a program needs a name so it can start a named descendant. [Program lookup](source.md#11-finding-programs)

| Naming rule | Consequence |
|---|---|
| The entry reaches a persistent root or spawns a named descendant | The spawn must name the child. A global initializer reaching a root makes every spawn in the program named. |
| `spawn cell f "word" args` | Append the literal word to the spawner’s name. It must contain 1–63 ASCII letters, digits, hyphens or underscores (`E010`). |
| `spawn cell f "word" args in shared` | Read the parent’s committed table as `shared` before global initialization. |
| Named spawn with no literal | Use the last component of `f`’s namespace. A root-namespace function needs an explicit word. An overlong implicit word or an explicit name for an unnamed worker is `E030`. |
| No roots or named descendants reached | Unnamed worker. Multiple instances can run without table contention. Its inherited store is read-only. |

Bedrock derives each named child’s table from the **chain** of
names starting at the original started cell. Display names joined with `.`
may coincide for distinct chains. The total name must fit in 231 bytes.
Restarting under the same chain finds its roots. A live cell retains its
name until it has ended, which can be after its handle drops. Named spawns
under a fork use their own real tables. `incognito=1` isolates the run’s
store changes.

Either form returns `None` for `SYS_E_BUSY`. A live named child can hold
the name, a WRITE grant can hold a named one-writer child's table, or
the replicator can have a writable window on the heap or store. The
moved argument handles are dropped. Passing a [local-only Channel](#channels-across-cells)
or exhausting cell slots or the object share returns `None` for
`spawn prog`. For `spawn cell`, those failures and a refusal with
`SYS_E_INVALID` end the spawner with a diagnostic.
For either form, a child fault during startup ends
the spawner with a diagnostic. An externally stopped child can return an
already-ended handle. Spawned cells charge resources to the
original program’s share, including RAM beyond each cell’s first 2 MiB,
Memory objects, stack aliases and capability-table growth. Resources become
available when the cell actually ends.

This worker receives the write end of a channel and keeps its counter in
the child table named by `"fred"`. The parent receives the count after the
child commits it.

```
persist count int

fn counter out wchan int = {
  count = count + 1
  commit count
  try send out count
}

fn main = {
  let out, inbox = channel int
  let child = try spawn cell counter "fred" out
  print (try recv inbox) "\n"
  assert try await child == 0
}
```

#### Independent starts

Use `spawn prog` when the child can share the caller’s budget and name
chain. With Instance WRITE, `std.instance.start` can instead fund a new
share for the program and its descendants. Supply a checked binary as
readable Memory, its byte length, an optional asset Memory and a positive
budget in whole 2 MiB blocks. The starter verifies the binary and required
assets. The runtime checks the argument type against the trailer. This path does no catalog lookup. The
caller retains both Memory handles and the Instance.

With Instance WRITE, the first cell can open a [retained boot
selection](system.md#booting-a-staged-system-offline) with
`std.instance.open_boot`. Pass the exact header as bytes and an empty
optional Program. The header names any required public catalog.
The declared argument type must match the root trailer. Failure leaves
the destination unchanged. The opened Program holds the verified
executable, asset bindings and direct dependencies.

`std.instance.start_program` borrows this Program. It requires the same
budget, Spaces and argument as `start`. Refusal leaves the grants available
for retry. After admission the caller can drop the Program immediately.

The Memory forms borrow a READ image and a mutable optional containing
the asset Memory, empty for an image with no assets. A public system
catalog needs READ. A private table must be frozen and solely held.

Pass mutable optionals holding distinct heap and store Spaces with READ,
WRITE and DELEGATE. For `start` and `start_program` also pass a mutable optional holding
the complete argument. Use `start0` for no argument. The opener checks
the interface against the supplied image. Admission moves the Spaces
and any argument, clearing the supplied optionals. A refusal leaves
all of them available for retry, including messages on any readers.
An independent argument cannot move a Space across memory shares.

With `group0`, the root’s end stops the remaining cells on its share.
Its Cell completes after [all members release their local resources](mailbox.md#6-cell_fork-and-the-cell-object).
Use `var owner = try child` and `let result = try std.instance.finish owner`.
`result.code` is the root’s exit. `result.abnormal` counts descendants
that faulted or exited with a positive code, even if their owners took
their results. Stops do not count. A count of −1 means overflow and
makes the evidence incomplete.

`finish` waits like `await`. It returns `None` for an ordinary Cell
without taking it, or when the wait loses the handle, is cancelled
while blocked or finds the result already taken. A successful `await`
or selected await on the same Cell takes the result and returns only
the root code. To stop on a deadline and keep both fields, keep the
owner in a waiting coroutine while another requests `std.instance.stop`
with the original index and incarnation.

Success means admission. A receiver that fails to import a malformed
native value has already taken ownership. Its exit releases the handles.
This is an early Cell failure and cannot turn into a retryable refusal.
Keep the Cell alive and use a reply from the program to establish readiness.
Wait for the old writer to exit before reopening its data.

Use the original label with its Spaces to preserve descendant identities.
A named child `home` of `#system` and a separate start with the label
`#system.home` print alike but open distinct tables.
[Example starter](../src/tests/funded.g)

### Timers

A cell has one deadline, its `WAIT`'s
([Waiting and waking](m3.md#the-deadline)). A coroutine has one too, the
`until` case of a `select`, and the scheduler gives Bedrock the
soonest.

```
fn patient rx rchan int -> int = {
  let deadline = monotime () + 250ms
  select {
    recv rx v => try v
    until deadline => -1
  }
}
```

```mermaid
flowchart LR
  a["select { …#59; until t => e }"] -- "not ready: t kept on the coroutine" --> s["scheduler: nothing can run"]
  s -- "WAIT for earliest t, then CLOCK" --> bedrock["Bedrock resumes the drain on event or deadline"]
  bedrock -- "time after WAIT" --> due["Wake due selects in deadline order"]
  due --> dispatch["Deliver events and retire deadlines of woken selects"]
  dispatch --> a
```

- **The case.** `until t => e` takes a `MonoTime` or `opt MonoTime`, written as an atom like a
  channel operand. A `select` has at most one (`E034`): the earlier of two
  deadlines is one deadline.
- **Ready.** The case is ready when the clock has reached `t`. Cases are
  tried in source order, and the clock is read where the case stands, one
  call of Bedrock, only when no case before it was ready. Written
  first, a deadline that has passed wins over a channel that is ready, and
  every evaluation reads the clock. Written last, the clock is read only
  when the coroutine would wait.
- **Waiting.** A `select` with an `until` case and no `default` suspends on
  its channels and its deadline. It runs the `until` case no sooner than
  `t`. It runs it later by what the host takes to wake a cell
  ([measured](measurements/wait-deadline.md)) and by what the cell's other
  coroutines take. The scheduler reads the clock after each `WAIT` and at
  each `yield ()`. While others keep the cell busy a program can count on
  no more. Native G reads it once in 64 turns, so a timer beside a
  coroutine that reads a stream without a pause can come some milliseconds
  late ([measured](measurements/native-turns.md)). The C backend reads it
  when it hands out events without waiting, and never between two
  coroutines that keep one another running. A coroutine that keeps its cell
  busy calls `yield ()` if a timer beside it matters. Selects found due
  at one reading run in the order of their deadlines. A cell with a
  coroutine waiting until a deadline is not deadlocked.
- **No deadline.** `until None` leaves the cell's wait untimed. An empty
  timer set gives `None` from `std.timer.next`. An enabled deadline of
  zero is already due.
- **`std.time.sleep d`.** [`std.time`](../src/std/time.g)'s `sleep` is a
  `select` with only an `until` case, `d` from now: the calling coroutine
  waits and the cell's others run.
- **Many timers.** [`std.timer`](../src/std/timer.g) keeps a set of
  timers, each due once or every period, as a heap in the loop that
  waits for them: the loop waits `until (std.timer.next ts)` beside its
  channels and takes what is due with `std.timer.due`. Its top comment
  shows the loop. Cases are tried in order, so a channel that always has
  a value keeps an `until` written after it from being tried, and the
  timers wait. Written first it is tried every time, for one reading of
  the clock.

For a finite deadline the scheduler batches `WAIT` and `CLOCK` when the
queue is empty. Behind an unread message it waits for a change to the
observed head or the deadline, then reads the clock separately.
The reading follows the wait even when an event arrived first. When a
channel wins a parked select, the scheduler removes its deadline as it
makes the coroutine ready. If that was the last sleeper, dispatch has
no further clock to read.

While a coroutine waits until a deadline, the cell's `WAIT` carries it:
a `send` shares its doorbell with the `recv` after it, and Bedrock
lends the cell's thread no later than the deadline
([the hand-off](m3.md#the-hand-off)). A request and its reply between two
cells then take 5.9 µs where they take 2.9, with one doorbell more, the
clock's ([measured](measurements/wait-deadline-lend.md)), and a `yield ()`,
which reads the clock, 1.3 µs where it takes 5 ns
([measured](measurements/wait-deadline.md#g)). A disabled deadline requires no clock reading.

### Scheduler

A FIFO run queue schedules coroutines. A direct call runs on the
caller's coroutine even when it can suspend. Native G saves the
[machine context](../lang/native/context.S) at a switch and resumes
with the call chain intact. The C backend expands suspending calls
into the root's state machine. When all coroutines wait, the
scheduler dispatches completion-queue events to their channels, waiting
spawns or loan owners and issues `WAIT` if needed, no later than the soonest deadline a
`select` waits until. Spawn and loan completion are also checked between
runnable coroutine turns. A cell with only unsatisfiable local waits exits
with status 2 and a report of each sleeping coroutine and its wait.
This includes a wait on a Bedrock pair made in the cell before either
end has been passed on. The scheduler first submits any queued pulls
and checks for completions. Bedrock reports inter-cell deadlock. A `print`
formats and writes after all its arguments have evaluated, without
interleaving other coroutines’ output in the same cell.

A coroutine reading from another cell may find a message each time it
asks. A `recv` then still lets the coroutines that are ready run first,
once for each message, or once for each batch of at most 16 that
`std.mailbox.prefetch` has fetched. So does a `select` without `default`
whose last case has the message. Native G does the same for every case of
such a `select`. The C backend does not, so there a busy channel written before
another case can keep the other coroutines waiting. A `select` with a
`default` never suspends, and a `send` with room at the receiver need not.
A loop of only those calls `yield ()`. The same goes for two coroutines
that keep one another running: the C backend takes no message from another
cell in between, and native G does.

## 5) What the compiler proves and says

The checker resolves names, types each function instance, checks control flow
and exhaustiveness, and rejects recursive calls. The memory pass checks
layout, lifetimes, shrinking, links, flatness and handle moves.
The coroutine pass propagates suspension through calls and blocks. The
last checks of a program enforce entry and cross-cell restrictions before
any code is generated. Generated code
checks indices, arithmetic, conversions and assertions where they execute.

A diagnostic line has the form `Eddd definition:statement Kind details`.
Tree definitions use full names. The number is the outer statement index,
with zero for a definition-level error. A syntax error before a name is
known can use `namespace.?:0` and give the file and line. Runtime check
failures use the function’s bare name and statement index.

| Code | Kind | Meaning |
|---|---|---|
| E001 | Unexpected | Grammar or terminator error. An inserted semicolon is reported as the end of the line. |
| E002 | Lexical | Invalid token, malformed number or unterminated literal. |
| E003 | Nesting | Parser depth exceeded. |
| E004 | Limit | A bounded compiler table, source unit or layout exceeded its limit. |
| E005 | UnknownType | Type name does not resolve to a type. |
| E006 | Duplicate | Duplicate or reserved definition, constructor or binding, a value or case that a `match` matches twice, or a `_` that stands for no case. |
| E007 | Unresolved | Unresolved value, constructor or qualified reference, ending in `(pending)` or `(final)` (below). |
| E008 | Type | Type mismatch or invalid operation, declaration, field annotation or program argument type. |
| E009 | Arity | Wrong number of arguments, results, fields or bindings, or a missing field without a zero value. |
| E010 | Literal | Literal, count, constant expression, string field or spawn word is invalid or out of range. |
| E011 | Generic | Inconsistent or undetermined generic types, a generic type's parameter that nothing binds, or a program hash requiring a template. |
| E012 | NonExhaustive | A `match` omits a variant or option case, or a match on a number has no `_`. |
| E013 | Discarded | Unhandled `bool` or option, discarded results after a comma, or a handle without an owning binding. |
| E014 | Immutable | Attempted modification or mutable borrow of an immutable place, slice element or `in` field pair. |
| E015 | Escape | A function or trailing block used as an escaping value. |
| E016 | ReturnFrom | Nonlocal return outside a trailing block or to the wrong function. |
| E017 | Recursion | Call cycle or cyclic constant definition. |
| E019 | Place | Operation needs an addressable place, a whole root for `commit` or a named handle for `drop`. |
| E020 | Flow | Invalid control transfer or a global initializer that suspends. |
| E021 | RootEscapes | Borrow may outlive its root, retarget to a different root, or escape via a store, result or `spawn coro`. |
| E022 | Shrunk | Shrink, move, replacement, call or suspension may invalidate a live or indirectly held borrow. |
| E023 | Link | Relative link lacks a unique matching root, or copying/using a part could invalidate its offsets. |
| E024 | NotFlat | Message or persistent type contains a borrow, or a persistent type contains a handle. |
| E025 | Schema | Invalid recursive layout, mapped or slice element, message handle position or use of a handle in bytes or across cells. |
| E026 | Stacks | More than 64 values at once in one function or 64 globals on stacks, unsupported variable-size or slice-owning layout, or a value requires a destination. |
| E027 | Moved | Use after move/drop, partial or repeated move, copy of a handle, or overwrite of a handle in use. |
| E028 | Namespace | Namespace and definition share a name. |
| E029 | Actor | Unsupported variable-size type in cross-cell transport or `decode`. |
| E030 | Persistent | Invalid spawn name or namespace binding, including a missing name or a commit through a read-only binding. |
| E031 | Raw | The program reaches a [raw code](#raw-code) construct. |
| E032 | Undefined | A bodyless function has an unrecognized builtin name, or the prelude declares only some root builtins. |
| E033 | Persist | Persistent key, zero value, enum tag type, schema size/depth, entry size or object-root limit violated. |
| E034 | Select | `select` has no cases, or more than one `until` case. |
| E036 | Prog | Program reads a record constant as executable code. |
| E037 | Deprecated | Write, mutable borrow or construction sets a deprecated field. |
| E038 | Unused | A named local is never used. |

An E007 line ends in what the name waits for. The label is relative to N,
the namespace of the definition the line names before its colon, or the
root for a line that names none (`?`).

- **`(pending)`:** a definition of N, or of a namespace under N, can still
  supply the name. That covers:
  - a name with no qualifier, unless it is `it` or the name of a namespace
    directly under N, which no definition there may take
  - a name whose qualifier reaches N or a namespace under N, as far as its
    namespaces exist, as lookup resolves it today
  - a name whose first word names no namespace yet, unless a definition of
    N has that name; for a full name, only when it is written in the root
  - a text's missing `fn main`
- **`(final)`:** no definition of N can supply it. That covers:
  - a name of another namespace
  - a qualified name one of whose words names a definition of the
    namespace it would have to be made in, a unit or a declared builtin
    among them, which can take no namespace (E028), or whose last word
    names a namespace, which no definition can take
  - a `use` path whose first word is a local, or whose last word names a
    definition
  - a qualified name or a `use` path in a standalone text, which can make
    no namespace
  - a full name after `cap`, which no kind has
  - a printer that `print` expands to

  A local does not hide a namespace in a type or a unit, so `sub.T` there
  stays pending. A namespace the writer could add under N to shadow what
  the name's first word reaches today, a namespace or a definition, is not
  counted: by that reading nearly every qualified name would be pending,
  and an invented name could not be told from a missing one.

A model writing N can put off the `(pending)` lines of its own definitions
until N is complete, and must fix the `(final)` ones. A line naming
another namespace's definition is that namespace's to fix. The label reads
one check, and it assumes the writer adds only to N or below.

- **A stale label:** a name that resolves outward today, to a definition
  of an enclosing namespace, is checked against that definition. A later
  definition of the same name in N makes such an error stale.
- **No label:** an unknown type written with no qualifier is E005, which
  has none.
- **Known mislabels:** a bare name that a block's `use` binds to a
  namespace, and a name in the root whose first word is `prelude`, read as
  `(pending)`, though nothing can supply them: no definition is found for
  the first, and the tree reader keeps the second's namespace name for the
  root's file.

For checkable examples, search by code in the [compiler fixtures](../lang/test).

### The stack report

`lang check src name` prints the globals occupying data stacks
and a line per walked function instance and block in creation order. Each
line gives `none`, or how many variable-size values it holds at once and
which of those places each value takes. Locals use their names, once per
backing stack for a tuple, and so do the parameters a function copies. Copied
arguments and other temporaries use `tmp`. Two values with the same place
never live at once. The stack each takes is chosen when the program runs. Block locations
are `function:statement` with `.2`, `.3`, etc. for further blocks in the same
statement. A function instance lists type bindings and block locations.
Prelude definitions are omitted.

```text
fn tests.hello.main none
fn tests.hello.report none
fn tests.hello.ns none
```

Suspending functions and blocks have additional `suspends fn …` or
`suspends block …` lines in the same order. A function that `spawn coro` or
`spawn cell` starts and that never suspends gets a `coro fn …` line.
Persistent roots occupy no data stack.

## 6) Source tools

### Reading and checking

Commands below use `_build/lang` from the repository root. `src` denotes a
source tree. A definition name on the command line is its full name without
the leading `@`.

| Command | Result |
|---|---|
| `lang list src [namespace]` | Entries in author order, followed by children. Definitions show their heads and first comment sentence. Free comments print in full, except an empty namespace header. |
| `lang show src name [columns]` | Definition and comment, then each directly referenced definition’s comment and head in first-reference order. A call of a declared builtin refers to its declaration. Optional width is 20–400 columns. |
| `lang find src name [--refs]` | Definitions matching a full name or dotted suffix. Add `--refs` for referring definitions and statement indices. Matches resolved references and calls of a declared builtin. A variant reference also counts for its enum. |
| `lang fmt src` | Paths of files differing from canonical short form. |
| `lang fmt src file-or-name`, `lang full src file-or-name` | Print a file (using the listed path) or a definition in short or full form. |
| `lang fmt src directory/`, `lang full src directory/` | Print every file under a directory of the tree in short or full form, in one run. The directory is a listed path up to a `/`, `src/` for the whole tree. Each file follows a line with its line count, a space and its listed path. |
| `lang check src name` | Type, memory and suspension checks on one definition and its dependencies. Print reports on success. |
| `lang build src name` | Check the named function as an entry and emit its reachable program as C on stdout. |
| `lang check src name file` | Make every check of the named program and write its requirements to the file: its code hash, the digest of its argument's type and `1` if it writes its one store or `0`, then a line for each program or binary it names. Generates no code. |
| `lang check src out/ name...` | That check of each program named, from one reading of the tree and in a process each, one a CPU at a time. Write its requirements to `out/name.deps`, its diagnostics to `out/name.err`, and its status in a line, in the order named. A tree that does not read, or defines a name twice, has no such lines. |
| `lang check src` | Check the whole tree, including unused definitions and every check of each program. Print definition and program counts. |
| `lang hash src name` | Check the definition and its dependencies and print text hash, code hash (or `-`) and name. Skips the checks of stacks, coroutines and programs. |
| `lang mains src` | List the fully qualified name of each `main` function outside the root namespace, one per line. The build uses this list to discover programs. |
| `lang sources src name...` | Print the [bound source hash](#source-identity) of each definition, one per line, from one reading of the tree. A name without a definition, or one that reaches a `use` that does not resolve, gives `-`. It checks no body. |
| `lang cursor` | Answer [cursor](#the-cursor) requests on stdin, one line each on stdout. |
| `lang cursor src` | Cut every definition of the tree at each token's end and middle and each line's end, and print how many cuts were judged wrong. Status 1 when any was. |

A **head** is one line. Omit function bodies and global initializers. Keep
types and constant values complete. In `show` and `find`, qualify the head’s
own name and render other names relative to its defining namespace.
Width-sensitive rendering can wrap fields, variants, parameters and operators
at legal continuation points. It keeps call arguments together except for
breaks inside arguments. An indivisible name, string, comment or call can
exceed the requested width. The rendering reads back with the same text hash.

A tree must parse and its namespace table must be valid even for a single
program check. Emission visits the chosen root and its dependencies breadth-first, following
references in source order. This determines function and global order. A hidden definition contributes nothing, including its initializer.
`lang check src` performs three passes.

1. Resolve and type-check the definitions together.
2. Check each function named `main` and each function named by `prog` once
   as a program, including memory, suspension and the
   [last checks](../lang/program.c): what crosses a cell, conversions of
   values that vary in size, persistent roots, blobs and raw forms.
3. Run memory and suspension checks on otherwise unreached definitions.
   A template is type-checked at instantiation. An unused template is checked
   for syntax and qualified names.
   The last two passes stop at the first failing root.

A trailing block is checked where it is written, even if the function it is
given to never calls it.
A check generates no code, so it does not say that the C emitter or another
backend has room for the program.

A standalone `.g` text supplies root-namespace definitions alongside the
prelude, the standard device bindings and `std.atomic`. `lang fmt file.g`
renders its text.
`lang check file.g [name]` checks every definition or the specified one and
its reach. `lang build file.g` uses `main` as entry and includes all text
definitions, even an unreferenced global’s initializer. `lang hash file.g main`
covers only `main` and what it reaches. To build an enrollable binary, use
`lang build src name` with the named entry in a source directory. Whole-text
binaries retain their extra initializers and carry no catalog interface.

A source unit holds up to 6,291,456 tokens and 24 MiB of text, excluding
the two backticks around each quoted identifier. Other limits include 64 bytes
per name of a definition, variant or namespace, eight namespace levels, 4,096
definitions and free comments per file, and parser nesting depth 64. The bounded compiler tables
define other enforced limits.
[Source limits](../lang/ast.h) · [Type-checker limits](../lang/check.h)

### The cursor

A model that writes G can be stopped at the first token after which its
text can no longer parse. `lang cursor` answers that of a text that ends
where the model is writing, read as root-namespace definitions with no
tree:

| Answer | Meaning |
|---|---|
| `complete` | The text parses as it stands. |
| `viable` | It does not parse yet, and some continuation of it may. |
| `final` and the first error | No continuation parses. |
| `refused` | The text does not fit a unit. The process says so at once, before the text arrives, then reads past it and goes on. |

A request is a line with the text's length in bytes and a newline, then the
text's bytes. The process answers until stdin ends, so a decoder can ask
once per token. A line that is not a length and a newline ends the process
with status 2.

- **The edge** is the first token a continuation can change.
  - **A token that can grow:** a word, a number, an operator that begins a
    longer one (`-` of `->`), or what the lexer could not finish that more
    text may: a string, a number (`0x`), a quote of `` `use` `` or a full
    name's `@`. When such a token touches the text's end it is the edge,
    or the number it runs on from is (`12m` can become `12ms`), or the
    quote while the text is still a prefix of `` `use` ``. Some of these
    stay errors whatever follows (`0xg`) and read as viable: a miss, never
    a false refusal.
  - **Otherwise:** the semicolon that the end of input supplied after the
    last token (`if c` can go on `then`), or the end of the text.
  - **Never:** `_`, or a character that begins no token, which more text
    cannot make valid. A newline the text wrote supplies a semicolon that stays
    (lang.md 2, "Semicolons").
- **Final or viable:** the parser notes when it reads the edge or anything
  after it. The first error is final when it is reported before that,
  since every token it rests on stays as it is. An error after that can
  come from a lookahead, `fn f a scene` before its `.`, or a word still
  being written, `let rec` before `rect`, so it is not final.
- **The sweep:** `lang cursor src` checks that rule against the tree. No cut
  of a definition may be final, and each whole definition must be
  complete. `lang/test.sh` runs it at token ends, token middles and line
  ends: on `src/` about 544,000 cuts, in under 4 seconds at -O2 on an M5
  Max.

### The two hashes

For a source directory, `lang hash` reports a text hash and a code hash.
The text hash is SHA-256 of byte `0x01` followed by the canonical full
definition, including its comment, with historical identifiers in their stored spelling.
Changing a referenced full name can
change this hash. File order, namespace headings and free comments are
outside all definition hashes.

The code hash describes checked structure and dependencies. Adding a `use`
and shortening references to the same definitions preserves both hashes.
In the graph it also preserves the bound source hash and tree root.

| Source component | Code-hash input |
|---|---|
| Local, parameter, block parameter, `it` | Position of the binding in scope |
| Field, variant, type variable | Position in its type, enum or signature. An explicit enum’s type hash includes its tag type, tag numbers and ordered field types. |
| Definition reference | Referenced code hash. Calls, `spawn coro` and `spawn cell` refer to the specialized function instance. `spawn` hashes its kind word. `print` refers to the printers it uses. |
| Named type | Underlying structure. Distinct names with identical structure can share a code hash. |
| `prog T`, `prog f` | Type kind alone for `prog T`. The expression `prog f` includes the referenced program instance. |
| `sourceof f` | The 32 bytes of the bound source hash. |
| Constant | Its type and folded value. Record constants use field order and referenced program instances. Counts use their numeric value. |
| Blob constant | Its type, kind 10 and the 32-byte Blob ID. |
| Function | Bare name and body, including the placement of runtime checks. A template has no standalone code hash (`-`). |
| Generic type | An instance hashes as a written type of its fields does, the arguments filled. Two instances whose arguments have one structure share a code hash. The generic type itself has none (`-`). |
| Global, persistent root | Full name and type, plus a global’s initializer or the root’s storage namespace and schema hash. The latter includes field and variant names, excluding the type’s own name. |
| Number with a unit | Its type and folded value, so `5ms` and `5000us` are one code. A non-negative `int` hashes as the integer literal of that value. |
| Other tokens | Language words and operators by spelling, integer literals by value, decimal and string literals as written. Comments contribute nothing. |

A function move generally preserves its code hash. A `spawn cell` without an
explicit word hashes the last namespace component of the target when present,
even if the child ultimately needs no name. Renaming a function, moving a
global, or changing a persistent schema can change the hash of every caller.

Mutually reachable definitions form a unit of at most 256 members. First
hash member bodies with intra-unit references replaced by a placeholder.
Repeat for as many rounds as members using each referenced member’s previous
hash. Sort distinct resulting hashes into classes. Hash the unit’s class
bodies with intra-unit references replaced by class numbers, then hash each
member as the unit hash and its class number. [Hash encoding](../lang/hash.c)

For a G program, `prog f` holds the root function’s code hash. It excludes
the toolchain and source locations. Equal hashes can produce different binary bytes through
duplicate structurally identical definitions or embedded persistent-root
source locations and type names. Different hashes can also compile to the
same bytes. An entry whose dependencies reach persistent state or program
spawn includes its namespace in its code hash. This covers the implicit
child name and relative persistent keys. The parameter’s structural
transfer type is a graph dependency, including the types carried by
channel and program values. The code of a caller that starts a program
also depends on the structural argument type it checks at admission.

For a C program, `binary DIGEST` pins the exact executable bytes. Updating
the digest constant to select a new binary changes the identity of the G
program that names it.

### The source graph

Garden’s source cell holds the canonical graph in its default store. Root 0
stores immutable, content-addressed definitions, namespaces and commits,
plus refs. Root 1 holds sessions, cached source objects and
pins. A namespace stores its comment and ordered entries. `src/` is the
directory projection. [Graph model](source.md#4-the-graph) · [Stored format](store.md#the-source-graph)

Home shares and pins a function by its **source hash**. This identifies
the definition’s full name, its text hash and the names and source hashes
of its direct dependencies. Editing a helper’s comment changes its text
and source hashes. Each caller that reaches the helper gets a new source
hash, even though its own text hash and the program’s code hash stay the
same. [Sharing source by hash](source.md#sharing-source-by-hash)

`lang graph store operation` operates on a local store file. The command
creates a missing store, serializes access with `store.lock` and replaces
the file by rename after a successful change. It compacts a growing store
once it has at least four 2 MiB blocks. `garden src` speaks to the running
source cell. Both use the same compiler with separate result and diagnostic
streams. Reads reconstruct the named tree from full forms, subject to the
source-unit size limit. Writes parse the input, resolve the resulting tree,
and write changed objects and the session root. Syntax errors, duplicate
names and table limits leave the tree intact. Both sessions and commits
may contain type errors or unresolved references. A missing target
keeps its spelling. Use `check where` to check a whole revision.
[Structural commits](source.md#structural-commits)

`where` denotes a session, ref head or 64-hex-digit commit hash. Session
names use 1–64 lower-case letters, digits or hyphens. Ref names use 1–58.
Neither may be a 64-hex-digit hash. Use `""` for the root namespace. Entry
names following `after` are local to the named namespace.

| Operation after `lang graph store` | Effect |
|---|---|
| `open ref session`, `sessions`, `abort session` | Open at a ref’s head or an empty tree, list open sessions with their ref and base, or discard a session and its conflicts. At most 16 sessions. |
| `put session namespace [after name]` | Read definitions and headings on stdin. Change existing definitions in place. Insert new entries together after `name` or at the end. Delete nothing: this is how to change one definition. |
| `replace-all session namespace` | Make the namespace comment, entries and order exactly stdin's. Delete every definition stdin does not define, and name them after the session root on a line `deleted: a, b`, none when none. |
| `delete session name`, `move session old new`, `place session name [after other]` | Delete a definition or empty namespace. Move renames a definition or an entire namespace subtree and updates references throughout the session. A namespace needs a vacant destination outside its subtree. Moving a single definition between namespaces appends it. Place reorders within a namespace, at the top when `after` is absent. |
| `import session dir`, `export where dir` | Import replaces the tree. A differing `.base` rebases an unedited session and refuses an edited one. Export writes changed short-form files, removes obsolete `.g` files and empty directories and preserves other files and dot names. `.base` holds the commit or session base, or 64 zeros, then a newline. |
| `commit session message [author]` | Verify the source structure and bindings and commit on the session base. Reject unresolved conflicts and unchanged non-merge trees. Advance the ref or merge concurrent changes, with the session as ours. The session remains open. |
| `merge ref where [session]` | Merge a ref or commit into the ref. Verify the incoming tree before fast-forwarding. A clean merge creates a two-parent commit. Source conflicts go to a named merge session (status 3). Structural errors leave the ref unchanged. |
| `conflicts session` | List `both`, `deleted` or `rebound` by name, including namespace comment conflicts and base/ours/theirs hashes. Writing the conflicted name clears it. |
| `log where`, `diff where where` | Log follows first parents (lower hash first on a merge). Diff lists added, removed or changed definitions and namespace-only changes to order or comments. |
| `show where name [columns]`, `list where [namespace]`, `find where name [--refs]`, `check where`, `hash where [name]` | Without a name, hash prints the root of the source tree. Graph listings prefix definition heads with their stored source hashes. Graph hash prints that hash, the code hash (or `-`) and the name. The directory hash command prints the text hash in its first column. |

The source-graph specification defines session transactions, conflict
resolution and mirror behavior in full. [Operations](source.md#6-the-operations) · [Merge](source.md#5-history-sync-and-merge) · [Mirror](source.md#7-the-mirror)
