# Writing G

A file is a namespace. An app in `src/rsms/pong.g` with a `fn main` has the
entry point `rsms.pong.main`. By convention, put your own work under your
username. These names are ordinary G names and work offline without an account.

Garden keeps its system programs and supervisor interface in `sys`, shared
libraries in `std`, and tests and demos in `tests`. For example, Home is
`sys.home` and it draws with `std.ui`. The prelude is visible everywhere.
Lookup starts with locals, then the current namespace and its parents.
Inside a block, `use std.scene` lets you write `scene.Msg` for the compositor
message type. The formatter adds or removes `use` as references change.
Use `@std.scene.Msg` to start at the root.

## Read, edit, run

From the repository root after `gmake`, ask the compiler by name.

```sh
_build/lang mains src                     # programs that define a main function
_build/lang list src tests.clicker        # names, signatures, first sentence of each comment
_build/lang show src tests.clicker.rect   # one body and the signatures it uses
_build/lang find src tests.clicker.rect   # resolved references to it
```

Here is a complete `src/tests/tally.g`. It prints `total 3`.

```
-- Total the enabled entries.

type Item = rec value int, enabled bool

fn total items view Item -> int = {
  var n = 0
  for item in items {
    if item.enabled then n = n + item.value
  }
  n
}

fn main = {
  var items = buffer Item
  push items Item { value = 3, enabled = true }
  push items Item { value = 8 }
  print "total " (total items) "\n"
}
```

```sh
_build/lang check src tests.tally.main
tools/build-app.sh tests.tally.main
./run.sh _build/tests/tally.g.bin
```

Check the program you're changing. `_build/lang check src` checks the whole
tree, including unused definitions. A syntax error anywhere in `src/` blocks
both checks. `gmake` formats the files in author order. Place new definitions
beside their callers or related definitions.

## Syntax and values

- **Calls.** Declare parameters with commas (`fn add a int, b int -> int = a + b`).
  Call with spaces (`add x y`). Group a nested call (`add (size x) y`).
  Call a zero-argument function with `()`. Omit the result arrow for a
  function that returns nothing. A block's last expression supplies its value.
  Use loops for repetition. The compiler rejects recursive calls.
- **Lines.** A newline after a name, literal or closing bracket ends a
  statement. Keep arguments together, break after an operator or comma, and
  write `} else {` on one line. A misplaced newline can silently change what
  a program computes. Comments start with `--`. [Line endings](lang.md#semicolons)
- **Names and types.** Names hold letters, digits and underscores. Start
  locals, functions, fields and namespaces with a lower-case letter, and user
  types, variants and constants with a capital. Namespaces have no capitals.
  `int` is signed 64-bit, `float` is 64-bit and `byte` is unsigned 8-bit.
  Literals take their type from context. Convert a value explicitly with
  `u32 n` or `int n`. [Types](lang.md#types)
- **Values.** `let` binds a value, `var` lets you assign to it. Named record
  fields may be omitted when they have a zero value (`enabled` above becomes
  false). A positional construction supplies every field. Use `if c then x
  else y` for a choice, `match` with one arm per variant for an enum, and
  `for i in 0..n` for indices zero through `n - 1`. [Expressions](lang.md#expressions-and-statements)
- **Collections.** `arr 4 T` has four elements. `buffer 4 T` starts empty and
  holds up to four. `arr T` gets its length at construction. `buffer T`
  grows on a data stack. Use `push xs v`, `xs.len` and `xs[i]`. Pass a
  `view T` for read/write access to elements, a `slice T` for read-only access,
  or a `ref buffer T` to grow the caller's buffer.
  `str` is a read-only slice of bytes.
- **Borrowing.** Binding an ordinary value copies it. A reference or view
  aliases its storage. Use `ref place` to take a reference, `r.field` to
  access it, and `copy r` for a value copy. A `ref T` parameter implicitly
  borrows its argument. A reference must fit within its
  storage's lifetime. A `push` preserves references into a growable buffer.
  Finish using them before trimming or replacing the buffer. [Binding and references](lang.md#binding-and-references)
- **Fallible results.** Handle a `bool` or `opt T` result. Use `if let v = e
  then … else …` to handle `None`. Use `try e` only when `None` or `false`
  should end this cell. Handles move when passed by value. Sending on an
  endpoint uses it in place. [Channels and ownership](lang.md#handles)

## When you need more

| When | Go straight to |
|---|---|
| A parse error or wrong argument count (`E001`, `E009`) | Check the preceding newline and the call's grouping. [Line endings](lang.md#semicolons) · [Arity examples](../lang/test/err_arity.g) |
| Unresolved name (`E007`) or type mismatch (`E008`) | Inspect the callee with `lang show` and check for a local hiding a namespace. An E007 ending in `(pending)` can still be supplied by a definition you have not written yet; one ending in `(final)` cannot. [Name lookup](lang.md#namespaces-and-files) · [What E007 waits for](lang.md#5-what-the-compiler-proves-and-says) · [Types](lang.md#types) |
| Unused local (`E038`) | Use the name, omit the binding for an ordinary result, or bind `_` to hold an unnamed value until scope exit. |
| Discarded result (`E013`) or immutable place (`E014`) | [Discarded results](../lang/test/err_discard.g) · [Immutable bindings](../lang/test/err_immutable.g) |
| A borrow escapes (`E021`), storage shrinks under a borrow (`E022`), or a handle moved (`E027`) | [Returning a local reference](../lang/test/err_root_return.g) · [Shrinking through a parameter](../lang/test/err_ref_shrinks.g) · [Handle moves](../lang/test/err_moved.g) |
| Keep data across starts | [A persistent counter](../src/tests/counter.g) · [Persistent roots and commit](lang.md#persistent-roots) |
| Run work concurrently | [Coroutines and channels in one cell](../src/tests/pingpong.g) · [Spawning worker cells](../src/tests/actors.g) |
| Draw a window or list a launchable app | [UI demo](../src/tests/uidemo.g) (`main` and `const APP App`) · [UI kit](home.md#5-the-kit-stdui) |

A diagnostic gives the definition and **statement index**. To find an example
of another code, substitute it in `rg -l 'E021 ' lang/test`. To read a linked
rule in a terminal, search for its heading, e.g.
`rg -n -A 15 '^### Binding and references' docs/lang.md`.
[Diagnostic reference](lang.md#5-what-the-compiler-proves-and-says)
