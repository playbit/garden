-- Standalone files only. Offsets refer to the exact bytes passed to read.
type Item = rec
  name int,
  name_end int,
  signed bool,
  negative bool,
  magnitude u64,
  start int,
  end int,
  literal bool,
  decl int,
  decl_end int,
  reference int,
  reference_end int,
  line int

type Result = rec error buffer 256 byte, line int, items buffer 16 Item

fn failure line int, message str -> Result = {
  var r = Result { line = line }
  for c in message {
    if c == 10 || r.error.len == 256 then break
    push r.error c
  }
  if r.error.len == 0 then { for c in "Could not check document" { push r.error c } }
  r
}

fn row text str, offset int -> int = {
  var line = 1
  for c in text[0..offset] { if c == 10 then line = line + 1 }
  line
}

-- Called only after Whole succeeds. The checker has resolved the names
-- and folded the constants. Keep its type identity and sign separately.
fn extract r ref Result, tree ref sys.compiler.types.Source, t ref sys.compiler.types.Table -> int = {
  use sys.compiler.types sys.compiler.parse sys.compiler.lex sys.compiler.fold
  let tokens = tree.input.tokens
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let n = tree.nodes[int d.node]
    let v = t.values[i]
    let id = types.read t tree n.a 0
    let k = t.items[int id].kind
    let line = row tree.input.source d.name
    if t.error.len != 0 || k != types.Int && k != types.U32 || v.state != fold.FOLDED then {
      r = failure line "Expected an int or u32 constant"
      return 1
    }

    -- The tree elides parentheses. Use the declaration delimiters from
    -- the lexer to include them but leave adjacent comments in place.
    var first = d.token
    while tokens[first].kind != lex.Const { first = first - 1 }
    var a = d.token
    while tokens[a].kind != lex.Equal { a = a + 1 }
    a = parse.after tree.input a
    var b = a
    while tokens[b].kind != lex.Semi { b = b + 1 }
    let last = tokens[b - 1]
    let stop = int (last.offset + last.length)
    var item = Item { name = d.name, name_end = d.end, signed = k == types.Int, negative = v.negative != 0, magnitude = v.magnitude, start = int tokens[a].offset, end = stop, decl = int tokens[first].offset, decl_end = stop, line = line }
    item.literal = last.kind == lex.Integer && (a + 1 == b || a + 2 == b && tokens[a].kind == lex.Minus)
    let expr = tree.nodes[int n.b]
    if expr.kind == parse.Name then {
      let ref_name = tokens[int expr.token]
      item.reference = int ref_name.offset
      item.reference_end = int (ref_name.offset + ref_name.length)
    }
    push r.items item
  }
  0
}

fn check text str -> Result = {
  use sys.compiler.lex sys.compiler.parse sys.compiler.snapshot sys.compiler.unit
  if text.len > 2048 then return failure 1 "Document exceeds 2048 bytes"
  var u = lex.Unit { }
  let issue = lex.scan u text
  if issue.len != 0 then return failure 1 issue
  var source = buffer byte
  parse.put source text
  var input = parse.Input { source[0..source.len], u.tokens[0..u.tokens.len] }
  var p = parse.Parser { }
  parse.file p input "" None
  if p.fault != parse.OK then {
    let message = parse.diagnostic p input ""
    return failure (row text (int input.tokens[p.pos].offset)) message
  }
  if p.first == 0 then return Result { }
  var s = snapshot.create snapshot.SPACES 0
  s.standalone = true
  var id = p.first
  while id != 0 {
    let n = p.nodes[int id]
    let tok = input.tokens[int n.token]
    let start = int tok.offset
    if n.kind != parse.Constant || p.nodes[int n.b].kind == parse.Blob then return failure (row text start) "Only scalar constants are allowed"
    if s.definitions.len == 16 then return failure (row text start) "At most 16 constants"
    push s.definitions snapshot.Definition { name = start, end = start + int tok.length, token = int n.token, node = id }
    id = n.next
  }
  let problem = snapshot.namespaces s text
  if problem.len != 0 then return failure 1 problem
  var out = buffer byte
  var r = Result { }
  if unit.checking s p input "" false (Some (ref r)) out == 0 || r.error.len != 0 then return r

  -- Whole diagnostics identify the declaration, not the physical line.
  var line = 1
  for d in s.definitions {
    let end = 5 + d.end - d.name
    if out.len > end && out[end] == 58 && lex.same out[5..end] text[d.name..d.end] then line = row text d.name
  }
  failure line out[0..out.len]
}

type Request = rec text buffer 2048 byte, reply wchan Result

fn worker request Request = {
  try send request.reply (check request.text)
}

fn read text str -> Result = {
  if text.len > 2048 then return failure 1 "Document exceeds 2048 bytes"
  var raw_text = buffer 2048 byte
  for c in text { push raw_text c }
  let reply, response = channel Result 1
  if let child = spawn prog worker Request { raw_text, reply } then {
    let answer = recv response
    if let status = await child then {
      if status == 0 then if let result = answer then return result
    }
  }
  failure 1 "Checker unavailable"
}
