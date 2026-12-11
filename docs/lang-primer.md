# Writing Garden programs in G

`src/a/b.g` is namespace `a.b`; its `fn main` is the program `a.b.main`,
one cell. Learn G and its libraries from the tree: `_build/lang list src
std.ui` (the window kit; its top comment is its manual), `_build/lang show
src <name>`, `src/prelude.g`, and `src/tests`: `ui_demo` (window),
`ping_pong` (coroutines), `actors` (cells), `counter` (persistence).

- Use snake_case for multiword namespace components. For example,
  `src/std/wgpu/command_encoder.g` defines `std.wgpu.command_encoder`.
- Write `if c then { … }` and `} else {` on one line.
- Calls are `f x y`; write `f (g x) (-1)`. No recursion or closures.
- `const N int = 5`; `Rect { 2, 3 }` builds a variant.
- No character literals (`65`, `"A"[0]`); build window text in a
  `buffer 64 byte` from `digit (x % 10)`; `print` formats numbers itself.
- In the kit, call `ui.again ()` after a click changes state, and after
  `ui.frame` to tick.
- `spawn coro f x` starts a coroutine and gives its task to `await`;
  `spawn cell f x` starts a cell of this program. There is no `go`.
- Reserved, among others: `at raw align from rec in type use go select default`.

Check a program with `_build/lang check src a.b.main` and build it with
`tools/build-app.sh a.b.main` (or `garden_build`). Load a window program as
a client of the compositor (`garden_load`) and read what it draws with
`garden_tree`. The [language spec](lang.md) has the full rules, and the
[primer benchmark](../tools/primer-bench/README.md) measures changes to this text.
