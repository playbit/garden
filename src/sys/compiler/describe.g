-- Type names at diagnostic sites. Keep the same whole words and
-- ellipsis at the byte limit as type_str.
type Text = rec bytes buffer 256 byte

fn put out ref Text, text str = {
  if out.bytes.len + text.len > 252 then {
    if out.bytes.len <= 252 then { for c in "..." { push out.bytes c } }
    return
  }
  for c in text { push out.bytes c }
}

-- Match tok_len in diagnostics only. Resolution compares the full name.
fn name out ref Text, word str = put out word[0..(if word.len > 32 then 32 else word.len)]

fn size out ref Text, value u32 = {
  var digits = arr 10 byte
  var start = 10
  var n = value
  loop {
    start = start - 1
    digits[start] = byte (48 + n % 10)
    n = n / 10
    if n == 0 then break
  }
  put out digits[start..10]
}

fn capability id u32 -> str = match id {
  1 => "Memory"
  2 => "Channel"
  3 => "Any"
  4 => "Display"
  5 => "Input"
  8 => "Clipboard"
  9 => "Space"
  10 => "Mailbox"
  11 => "Instance"
  _ => "?"
}

fn word kind types.Kind -> str = match kind {
  types.Unbound => "none"
  types.Unit => "no value"
  types.Never => "never"
  types.Int => "int"
  types.Byte => "byte"
  types.Float => "float"
  types.Bool => "bool"
  types.I8 => "i8"
  types.I16 => "i16"
  types.I32 => "i32"
  types.U16 => "u16"
  types.U32 => "u32"
  types.U64 => "u64"
  types.F32 => "f32"
  types.Cell => "cell"
  types.Range => "a range"
  types.Fixed | types.Array => "arr"
  types.Bound | types.Buffer => "buffer"
  types.View => "view"
  types.Ref => "ref"
  types.Link => "link"
  types.Optional => "opt"
  types.Packed => "packed"
  types.Send => "wchan"
  types.Receive => "rchan"
  types.Task => "task"
  types.Slice => "slice"
  types.Prog => "prog"
  types.Program => "cap prog"
  types.Object => "obj"
  types.Opened => "opened"
  _ => "?"
}

fn single t ref types.Table, x types.Type -> bool = match x.kind {
  types.Named => x.b == 0
  types.Alias | types.Variable | types.Unbound => true
  types.Slice => t.items[int x.a].kind == types.Byte
  _ => byte x.kind <= byte types.Cell
}

type Frame = rec
  list u32,
  results u32,
  named bool,
  function bool,
  parens bool,
  comma bool

fn write out ref Text, t ref types.Table, s ref types.Source, root u32 = {
  var stack = arr 65 Frame
  var depth = 0
  var id = root
  while out.bytes.len <= 252 {
    if id != 0 then {
      if depth == stack.len then {
        put out "..."
        id = 0
        continue
      }
      let x = t.items[int id]
      id = 0
      var frame = Frame { }
      match x.kind {
        types.Named | types.Alias => {
          name out (types.spelling s s.nodes[int x.a])
          if x.b == 0 then continue
          frame.named = true
          frame.list = x.b
        }
        types.Tuple => frame.list = x.a
        types.Function => {
          frame.function = true
          put out "(fn"
          if x.a != 0 then put out " "
          frame.list = x.a
          frame.results = x.b
        }
        types.Variable => {
          if int x.a < t.variables.len then name out (parse.spelling s.input (int t.variables[int x.a])) else put out (if x.a == 0 then "T" else "U")
          continue
        }
        types.Cap => {
          put out "cap "
          put out (capability x.a)
          continue
        }
        _ => {
          if x.kind == types.Slice && t.items[int x.a].kind == types.Byte then {
            put out "str"
            continue
          }
          if (x.kind == types.Prog || x.kind == types.Program) && t.items[int x.a].kind == types.Unit then {
            put out (if x.kind == types.Prog then "prog0" else "cap prog0")
            continue
          }
          put out (word x.kind)
          if x.a != 0 then put out " "
          if x.kind == types.Fixed || x.kind == types.Bound then {
            size out x.b
            put out " "
          }
          if x.a == 0 then continue
          frame.named = true
          id = x.a
        }
      }
      stack[depth] = frame
      depth = depth + 1
      continue
    }
    if depth == 0 then return
    let top = depth - 1
    var frame = stack[top]
    if frame.parens then put out ")"
    if frame.list == 0 && frame.results != 0 then {
      put out " -> "
      frame.list = frame.results
      frame.results = 0
      frame.comma = false
    }
    if frame.list == 0 then {
      if frame.function then put out ")"
      depth = top
      continue
    }
    let pair = t.items[int frame.list]
    id = pair.a
    if frame.named then {
      frame.parens = !single t t.items[int id]
      put out (if frame.parens then " (" else " ")
    } else if frame.comma then put out ", "
    frame.comma = true
    frame.list = pair.b
    stack[top] = frame
  }
}
