# Garden for Sublime Text

Syntax highlighting for the app language, glang (`.g` files,
[docs/lang.md](../../docs/lang.md)), plus its comment toggle (`--`),
indentation, two-space tabs, a ruler at the renderer's 100 columns, and the
symbol list (Goto Symbol shows every `fn`, `type`, `const`, `global`, `persist`
and `resource`).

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
  rules read one. A `resource` has no header: what follows its name is
  scoped as an expression. Any other word directly after a decimal number
  is its unit (`12ms`).
- **Type words** follow `lang/parse.c`: the primitives (`prim_types`: `int
  byte float bool i8 ... f32 cell str`) and the type constructors
  (`con_types`, with `arr` and `buffer`). In an expression a constructor is
  one only before a count, a type's name or a type word, as in `decode prog
  int bytes`, and a name anywhere else. `point` is one only directly after
  the `=` of a type definition.
- **Builtins** are the table at the top of `lang/sys.c` (`write exit print
  push trim recv send ...`) without its type words, but for `prog`, which
  is both. A builtin is the head of a call, so its word is shown as one only
  with an argument after it on its line, as in `load u32 bytes 8` and
  `monotime ()`, and not where the word is itself an argument, directly after
  a name, a literal or a closing bracket (`print "drew " frames "\n"`). It
  is a name anywhere else (`frames = frames + 1`). An argument that is a
  block is not looked for, since a `{` there may be the body of a `for`.
- **Not looked up:** a name of the program's own is shown as the builtin or
  the constructor of that name where it stands as one could: a function
  called `write` in `write s bytes`, the first parameter in `{ store hz =>
  ... }` and an argument called `link` in `open s link fs.READ`.
- **Definitions** are scoped for the symbol list: a function's parameters
  and its parameter types, a record's fields, an enum's variants and their
  fields. `resource` is no keyword, so it begins a definition only at the
  start of a line, with a name and a string after it. A definition's header
  ends at a `;` or where its line ends after a name, a literal or a closing
  bracket, as the lexer ends it (docs/lang.md 2, "Semicolons").

When the lexer, the keywords, the type words or the builtins change, change
`glang.sublime-syntax` with them and add a line to `syntax_test_glang.g`.

## Testing

Open `syntax_test_glang.g` in Sublime Text with the package installed and
run Tools > Build (the "Syntax Tests" build system). The file is not
canonical glang, and `tools/format.sh` leaves it alone.
