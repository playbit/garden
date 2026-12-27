-- The int and u32 constants of one G file, as the compiler checks them.
-- An editor binds a control to a constant by name, and replaces exactly
-- the bytes that hold its value. The file is all there is. A constant
-- that uses another namespace, or a unit of the prelude such as 4KiB, is
-- refused here with its name, and may be right in its program.
type Kind = enum#u32 Unknown#0 | Int#1 | U32#2

-- A Literal is one number, with its sign. A Computed value is worked out
-- from an expression, which only its author may replace. A Refused
-- constant has no value, and says why. One with no name is the file.
type Form = enum#u32 Refused#0 | Literal#1 | Computed#2

-- Offsets are bytes of the file. The declaration runs from its const to
-- the end of its value, which starts at first.
type Constant = rec
  name buffer 64 byte,
  kind Kind,
  form Form,
  value int,
  start int,
  first int,
  end int,
  why buffer 256 byte

-- ---- In the compiler ----

-- The lexer leaves the backticks out of a quoted name, which is `use`.
fn quote input ref parse.Input, i int -> int = if input.tokens[i].kind == lex.Lower && lex.same (parse.spelling input i) "use" then 1 else 0

fn located input ref parse.Input, d snapshot.Definition -> Constant = {
  var c = Constant { }
  for b in parse.spelling input d.token { push c.name b }
  var start = d.token - 1
  while input.tokens[start].kind == lex.Comment { start = start - 1 }
  var equal = d.token
  while input.tokens[equal].kind != lex.Equal { equal = equal + 1 }
  var ty = parse.after input d.token
  while input.tokens[ty].kind == lex.Lparen { ty = parse.after input ty }
  var rest = parse.after input ty
  while input.tokens[rest].kind == lex.Rparen { rest = parse.after input rest }
  if rest == equal then {
    if lex.same (parse.spelling input ty) "int" then c.kind = Int
    if lex.same (parse.spelling input ty) "u32" then c.kind = U32
  }
  let first = parse.after input equal
  var last = first
  var depth = 0
  loop {
    match input.tokens[last].kind {
      lex.Lparen | lex.Lbrace | lex.Lbracket => depth = depth + 1
      lex.Rparen | lex.Rbrace | lex.Rbracket => depth = depth - 1
      _ => { }
    }
    var next = parse.after input last
    if input.tokens[next].kind == lex.Semi && input.tokens[parse.after input next].kind == lex.Else then next = parse.after input next
    if depth == 0 && input.tokens[next].kind == lex.Semi || input.tokens[next].kind == lex.End then break
    last = next
  }
  c.start = int input.tokens[start].offset
  c.first = int input.tokens[first].offset - quote input first
  c.end = int input.tokens[last].offset + int input.tokens[last].length + quote input last
  let number = if input.tokens[first].kind == lex.Minus then parse.after input first else first
  c.form = if number == last && input.tokens[number].kind == lex.Integer then Literal else Computed
  c
}

-- The checked table holds the type and the folded value. Read them and
-- evaluate nothing here.
fn publish rows ref buffer Constant, tree ref types.Source, t ref types.Table, index int = {
  let d = tree.definitions[index]
  let item = t.values[index]
  let kind = t.items[int (instance.field_type t tree tree.nodes[int d.node] 0)].kind
  if item.state != fold.FOLDED || kind != types.Int && kind != types.U32 then return
  var c = located (ref tree.input) d
  c.kind = if kind == types.Int then Int else U32
  c.value = if item.negative == 0 then int item.magnitude else -1 - int (item.magnitude - 1)
  push rows c
}

-- The type as written is enough to say whose fault this is. A value
-- always comes with the checked type.
fn refuse rows ref buffer Constant, input ref parse.Input, d snapshot.Definition, why str = {
  var c = located input d
  if c.kind == Unknown then return
  c.form = Refused
  explain (ref c) why
  push rows c
}

fn explain c ref Constant, why str = {
  for i in 0..why.len {
    if c.why.len == 256 || why[i] == 10 then return
    push c.why why[i]
  }
}

-- ---- In a cell of its own ----

-- A person is typing the text, and the compiler can meet one it cannot
-- survive or that takes seconds. Then this program ends or runs on, and
-- the editor keeps its draft and its window. It ends with its text.
-- A constant costs what it reaches, so a text of nothing but one long
-- chain is the worst. At this size that is seconds, not minutes.
const LIMIT int = 65536

type Start = rec request cap Memory, len int, out wchan Constant

-- What starts main on source, the text of the file at path. The channel
-- closes after the last constant. The program's status is then 0, or the
-- check did not finish. None for a text over LIMIT, or a path that is
-- too short to end in .g or over 1,024 bytes. Give the file's own
-- name, with or without its folders. By another name the check could take
-- what the text has of another file for something in this one.
fn request path str, source str, out wchan Constant -> opt Start = {
  if path.len <= 2 || path.len > 1024 || source.len > LIMIT then return None
  let len = 12 + 2 * path.len - 1 + source.len
  let memory = try memcreate ((len + 4095) / 4096 * 4096)
  let bytes = try map memory
  var end = field bytes 0 path[0..path.len - 1]
  bytes[end - 1] = 47
  end = field bytes end path
  let _ = field bytes end source
  Some Start { clone memory, len, out }
}

fn field bytes view byte, start int, text str -> int = {
  store bytes start (u32 text.len)
  for i in 0..text.len { bytes[start + 4 + i] = text[i] }
  start + 4 + text.len
}

fn main start Start = {
  let bytes = map slice byte start.request
  var rows = buffer Constant
  inspect bytes[0..start.len] rows
  for row in rows { try send start.out row }
}

-- A file refused as a whole has no rows yet.
fn inspect data str, rows ref buffer Constant = {
  var s = snapshot.create ()
  var u = lex.Unit { }
  var p = parse.Parser { }
  var text = buffer byte
  var out = buffer byte
  var status = unit.parse_files s data u p text out
  if status == 0 then {
    var input = parse.Input { text[0..text.len], u.tokens[0..u.tokens.len] }
    status = unit.check_unit s p input "" false rows out
  }
  if status != 0 then {
    assert rows.len == 0
    var c = Constant { }
    explain (ref c) out[0..out.len]
    push rows c
    return
  }
  let path = 4 + int (load u32 data 0)
  let source = path + 4 + int (load u32 data path) + 4
  for i in 0..rows.len {
    let c = ref rows[i]
    c.start = c.start - source
    c.first = c.first - source
    c.end = c.end - source
  }
}
