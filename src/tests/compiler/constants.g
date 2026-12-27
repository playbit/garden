-- The constants of one file, asked for as an editor does.
-- run: compiler constants: ok
fn put out ref buffer byte, text str = { for b in text { push out b } }

fn number out ref buffer byte, value int = {
  if value < 0 then push out 45
  var digits = arr 20 byte
  var start = digits.len
  var left = value
  loop {
    let digit = left % 10
    start = start - 1
    digits[start] = byte (48 + (if digit < 0 then -digit else digit))
    left = left / 10
    if left == 0 then break
  }
  put out digits[start..digits.len]
}

-- One line a constant: its form, name, type and value, then the bytes
-- its offsets select. A refusal ends with its reason.
fn line out ref buffer byte, c sys.compiler.constants.Constant, source str = {
  use sys.compiler.constants
  put out (match c.form {
    constants.Refused => "refused "
    constants.Literal => "literal "
    constants.Computed => "computed "
  })
  put out c.name
  if c.kind == constants.Int then put out " int " else if c.kind == constants.U32 then put out " u32 "
  if c.form != constants.Refused then number out c.value
  put out " ["
  put out source[c.start..c.first]
  push out 124
  put out source[c.first..c.end]
  put out "] "
  put out c.why
  push out 10
}

fn check source str, expected str = checkat "example/reader.g" source expected

fn checkat path str, source str, expected str = {
  use sys.compiler.constants
  let out, rows = channel constants.Constant 4
  let child = try spawn prog constants.main (try constants.request path source out)
  var said = buffer byte
  for c in rows { line (ref said) c source }
  assert try await child == 0
  if std.ap.equal said expected then return
  print "expected\n" expected "got\n" said
  panic "compiler constants: FAILED\n"
}

-- A definition can follow its use. Only the numbers are listed.
-- One bad constant leaves the others their values.
-- What a function does with a constant is not the constant's business.
-- Without a whole file there is no answer about any part of it.
-- A name through the file's own namespace is the file's.
-- One function with more names than the compiler binds.
fn main = {
  check "" ""
  check "const FONT_SIZE int = 14 -- points\n" "literal FONT_SIZE int 14 [const FONT_SIZE int = |14] \n"
  check "const LINE int = FONT_SIZE * 3 / 2\nconst NAME str = \"x\"\nconst FONT_SIZE int = 14\nconst BIG bool = FONT_SIZE > 20\n" "computed LINE int 21 [const LINE int = |FONT_SIZE * 3 / 2] \nliteral FONT_SIZE int 14 [const FONT_SIZE int = |14] \n"
  check "const A u32 = 0x3060F0\nconst B int = -5\nconst C int = (5)\nconst D int = -(5)\nconst E int = B\n" "literal A u32 3170544 [const A u32 = |0x3060F0] \nliteral B int -5 [const B int = |-5] \ncomputed C int 5 [const C int = |(5)] \ncomputed D int -5 [const D int = |-(5)] \ncomputed E int -5 [const E int = |B] \n"
  check "const A int = -9223372036854775808\nconst B int = 9223372036854775807\nconst C u32 = 4294967295\n" "literal A int -9223372036854775808 [const A int = |-9223372036854775808] \nliteral B int 9223372036854775807 [const B int = |9223372036854775807] \nliteral C u32 4294967295 [const C u32 = |4294967295] \n"
  check "const A int = MISSING + 1\nconst B u32 = -1\nconst C int = 7\n" "refused A int  [const A int = |MISSING + 1] E007 example.reader.A:1 Unresolved MISSING (pending)\nrefused B u32  [const B u32 = |-1] E010 example.reader.B:1 Literal -1 does not fit u32\nliteral C int 7 [const C int = |7] \n"
  check "const A int = B\nconst B int = A\n" "refused A int  [const A int = |B] E017 example.reader.A:1 Recursion example.reader.A -> example.reader.B -> example.reader.A\nrefused B int  [const B int = |A] E017 example.reader.B:1 Recursion example.reader.B -> example.reader.A -> example.reader.B\n"
  check "const A int = 7\n\nfn main = { std.missing.call A true }\n" "literal A int 7 [const A int = |7] \n"
  check "const A int = 7\nconst B int = = 3\n" "refused  [|] E001 example.reader.B:1 Unexpected expected an expression, got \"=\"\n"
  check "const A int = 7\nconst A int = 8\n" "refused  [|] E006 example.reader.A:0 Duplicate A is defined twice\n"
  check "const A int = { 1; 2 } -- two\nconst B u32 = if true then 1\nelse 2\nconst C str = 5\nconst D int = 4KiB\n" "refused A int  [const A int = |{ 1; 2 }] E010 example.reader.A:1 Literal a constant is literals, constants and operators\nrefused B u32  [const B u32 = |if true then 1\nelse 2] E010 example.reader.B:1 Literal a constant is literals, constants and operators\nrefused D int  [const D int = |4KiB] E007 example.reader.D:1 Unresolved KiB (pending)\n"
  check "const A (int) = 5\nconst B ((u32)) = MISSING\nconst C int = 1\n" "literal A int 5 [const A (int) = |5] \nrefused B u32  [const B ((u32)) = |MISSING] E007 example.reader.B:1 Unresolved MISSING (pending)\nliteral C int 1 [const C int = |1] \n"
  check "const A int = `use`\nconst B int = 1 + `use` -- end\nconst `use` int = 4\nconst D int = `use` * 2\n" "refused A int  [const A int = |`use`] E007 example.reader.A:1 Unresolved use (pending)\nrefused B int  [const B int = |1 + `use`] E007 example.reader.B:1 Unresolved use (pending)\nliteral use int 4 [const `use` int = |4] \nrefused D int  [const D int = |`use` * 2] E007 example.reader.D:1 Unresolved use (pending)\n"
  let own = "const A int = 1\nconst B int = reader.A\nconst C int = file.A\n"
  checkat "reader.g" own "literal A int 1 [const A int = |1] \ncomputed B int 1 [const B int = |reader.A] \nrefused C int  [const C int = |file.A] E007 reader.C:1 Unresolved file.A (pending)\n"
  check own "literal A int 1 [const A int = |1] \ncomputed B int 1 [const B int = |reader.A] \nrefused C int  [const C int = |file.A] E007 example.reader.C:1 Unresolved file.A (pending)\n"
  var text = buffer byte
  put (ref text) "const A int = 5\nfn f = {\n"
  for i in 0..4200 {
    put (ref text) "let n"
    number (ref text) i
    put (ref text) "=1\n"
  }
  put (ref text) "}\nconst B int = A\n"
  check text "refused  [|] too many visible bindings\n"
  print "compiler constants: ok\n"
}
