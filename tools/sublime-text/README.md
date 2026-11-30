# Garden for Sublime Text

Syntax highlighting for the app language, glang (`.g` files,
[docs/lang.md](../../docs/lang.md)), plus its comment toggle (`--`),
indentation, two-space tabs, a ruler at the renderer's 100 columns, and the
symbol list (Goto Symbol shows every `fn`, `type`, `const`, `global` and `persist`).

Install it by linking this directory into Sublime Text's packages as
`Garden`, the name the syntax test expects:

```bash
ln -s "$PWD/tools/sublime-text" ~/Library/Application\ Support/Sublime\ Text/Packages/Garden
```

## What it follows

- **Words, literals and punctuation** follow `lang/lex.c` exactly: a number run
  into a keyword (`12then`), a hexadecimal one with no digits or run into
  letters (`0x`, `0x12px`), a string with no closing quote on its line and
  any character that begins no token (a `_` outside a word, an `@` not
  directly before a name) are marked invalid, since the lexer refuses them.
  After the name in a definition's header, outside parentheses, no such
  character is marked, and a number or a string only where the header's
  rules read one. Any other word directly after a decimal number is its
  unit (`12ms`).
- **Type words** follow `lang/sys.c`: the primitives (`int byte float bool
  i8 ... f32 cell`) and `str`, and the type constructors (`arr buffer view
  slice ref link opt packed cap wchan rchan task`), also where they are
  written as values (`buffer Node` is an empty buffer).
- **Builtins** are the table at the top of `lang/sys.c` (`write exit print
  push trim recv send ...`) and `commit` from docs/lang.md section 3.
- **Definitions** are scoped for the symbol list: a function's parameters
  and its parameter types, a record's fields, an enum's variants and their
  fields. A definition's header ends at a `;` or where its line ends after
  a name, a literal or a closing bracket, as the lexer ends it (docs/lang.md
  2, "Semicolons").

When the lexer, the keywords or the builtins change, change
`glang.sublime-syntax` with them and add a line to `syntax_test_glang.g`.

## Testing

Open `syntax_test_glang.g` in Sublime Text with the package installed and
run Tools > Build (the "Syntax Tests" build system). The file is not
canonical glang, and `tools/format.sh` leaves it alone.
