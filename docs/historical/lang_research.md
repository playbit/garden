# G syntax measurements

The [G specification](../lang.md) defines the syntax. These comparisons use
the OpenAI `cl100k_base` and `o200k_base` encodings. The counts apply to
the spellings shown, including explicit semicolons. The [parser fixtures](../../lang/test/research.g)
use the selected forms.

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
| type | `buffer int` | 2, measured as `vec int` |
| type | `Vec<i32>` | 4 |
| type | `i32[>..]` (goose) | 6 |
| type | `link Node` | 2 |
| type | `Node&<u32>` (goose) | 6 |
| loop | `var items: Item[>..] = []; for i in 0..n { items.push(Item { i, 0.0 }); }` (goose) | 30 |
| loop | `var items = buffer Item; for i in 0..n { push items Item { i, 0 }; };` | 24, measured with `vec` |
| layout | one function on one line / the same over three indented lines | 14 / 16 |

Calls by juxtaposition avoid delimiters. Word type constructors and common
type names such as `int` typically take one token per word. The two buffer
examples were measured using the earlier spelling `vec`.

On the 63 files in `src/` at `5d5d7484`, the four renderings below
represent the same syntax tree. The semicolon count excludes comment
lines and includes 60 semicolons inside strings.

| Form | Lines | Bytes | `;` | `cl100k` | `o200k` |
|---|---:|---:|---:|---:|---:|
| with `;`, a line up to 100 columns: the canonical form before | 7,263 | 297,195 | 4,069 | 88,701 | 88,825 |
| with `;`, a statement a line | 7,612 | 298,579 | 4,069 | 89,021 | 89,144 |
| no `;`, a line up to 100 columns | 7,263 | 293,317 | 191 | 88,539 | 88,660 |
| no `;`, a statement a line: the canonical form | 7,610 | 294,564 | 60 | 88,947 | 89,067 |

Removing line-ending semicolons alone barely changed the token count
because the encoders often merge the semicolon with the newline.
Putting each statement on its own line made the canonical format easier
to diff. Compared with the previous canonical format, it used 0.9%
fewer bytes and about 0.28% more tokens.

## 2) Function syntax

| Parameters | `mul` | `send` | `Todo` |
|---|---:|---:|---:|
| `a int, b int` (chosen) | 14 | 15 | 13 |
| `a int b int` | 13 | 13 | 12 |
| `a: int, b: int` | 16 | 18 | 15 |
| `(a int) (b int)` (OCaml) | 17 | 18 | |
| `(a: int, b: int)` (Rust, with `int`) | 17 | 18 | 17 |

Commas bound multi-word types such as `cap Channel` and `opt cap Any`.
A parameter name followed by its type needs no colon. Parentheses around
a function-typed parameter keep its arrow distinct from the enclosing
function's result.

## Other syntax choices

- `then` and `else` delimit the branches of an expression where the
  condition and branches can themselves be calls by juxtaposition.
- `xs[i]` costs the same as `xs:i` on the simple index example (six
  tokens for the binding). Brackets also enclose compound indices and slices.
- `var items = buffer Item` constructs an empty typed buffer. `ref`
  explicitly takes a reference. In a binding, a reference aliases its
  target and `copy` reads out the value. A function's parameter type
  declares when a call takes a reference implicitly.
- `wchan` and `rchan` each take two tokens following a space. They name
  the capability's direction. [Channel semantics](../lang.md)
