-- Integer constants used as array and buffer counts. Keep a sign and
-- an unsigned magnitude so both -2^63 and 2^64-1 fit without a cast.
type Integer = rec magnitude u64, negative u32

type Entry = rec magnitude u64, negative u32, state u32

fn maximum kind types.Kind -> u64 = match kind {
  types.Byte => 255
  types.U16 => 65535
  types.U32 => 0xffffffff
  types.U64 => 0xffffffffffffffff
  types.I8 => 127
  types.I16 => 32767
  types.I32 => 0x7fffffff
  types.Int => 0x7fffffffffffffff
  _ => 0
}

fn signed kind types.Kind -> bool = kind == types.Int || kind == types.I8 || kind == types.I16 || kind == types.I32

fn valid value Integer, kind types.Kind -> bool = {
  let limit = maximum kind
  if value.negative == 0 then return value.magnitude <= limit
  signed kind && value.magnitude <= limit + 1
}

fn number value u64, negative u32 -> Integer = Integer { value, (if value == 0 then u32 0 else negative) }

fn combine t ref types.Table, kind types.Kind, op lex.Kind, x Integer, y Integer -> Integer = {
  let a = x.magnitude
  let b = y.magnitude
  let negative = x.negative ^ y.negative
  match op {
    lex.Plus | lex.Minus => {
      if negative == 0 == (op == lex.Plus) then {
        if a <= 0xffffffffffffffff - b then return number (a + b) x.negative
      } else if a >= b then return number (a - b) x.negative else return number (b - a) (1 - x.negative)
    }
    lex.Star => { if b == 0 || a <= 0xffffffffffffffff / b then return number (a * b) negative }
    lex.Slash | lex.Percent => {
      if b == 0 then types.fail t "division by zero" else if x.negative != 0 && y.negative != 0 && a == 0x8000000000000000 && b == 1 then types.fail t "integer constant overflow" else if op == lex.Slash then return number (a / b) negative else return number (a % b) x.negative
    }
    lex.Bar | lex.Amp | lex.Caret | lex.Shl | lex.Shr => {
      if signed kind then types.fail t "expected an unsigned integer" else {
        if op == lex.Bar then return number (a | b) 0
        if op == lex.Amp then return number (a & b) 0
        if op == lex.Caret then return number (a ^ b) 0
        let width = if kind == types.Byte then u64 8 else if kind == types.U16 then u64 16 else if kind == types.U32 then u64 32 else u64 64
        if b >= width then types.fail t "shift exceeds integer width" else if op == lex.Shl then return number (a << b & maximum kind) 0 else return number (a >> b) 0
      }
    }
    _ => types.fail t "expected an integer operator"
  }
  types.fail t "integer constant overflow"
  Integer { }
}

fn declaration s ref types.Source, n parse.Node -> int = {
  let ref_token = s.refs[int n.token]
  if ref_token == 0 || ref_token >= 0x80000000 then return -1
  types.member s (ref_token - 1)
}

fn scalar s ref types.Source, ty u32 -> types.Kind = {
  var n = s.nodes[int ty]
  if n.kind == parse.NamedType then {
    let index = declaration s n
    if index < 0 then return types.Invalid
    let d = s.nodes[int s.definitions[index].node]
    if d.kind != parse.Type then return types.Invalid
    n = s.nodes[int d.a]
  }
  if n.kind != parse.Primitive then return types.Invalid
  types.scalar (types.spelling s n)
}

type Frame = rec
  id u32,
  kind types.Kind,
  member int,
  right bool,
  left Integer

-- A constant can be referenced from both sides of a long expression.
-- Each declaration is evaluated once. A second visit while evaluating
-- it is a cycle, including through a different declaration.
fn count t ref types.Table, s ref types.Source, start u32 -> u32 = {
  var stack = buffer Frame
  var depth = 0
  var id = start
  var kind = types.U32
  var result = Integer { }
  while t.error.len == 0 {
    if id != 0 then {
      let n = s.nodes[int id]
      var frame = Frame { id = id, kind = kind }
      id = 0
      match n.kind {
        parse.Integer | parse.Unary => {
          var literal = n
          var minus = u32 0
          while literal.kind == parse.Unary && s.input.tokens[int literal.token].kind == lex.Minus {
            minus = 1 - minus
            literal = s.nodes[int literal.a]
          }
          if literal.kind == parse.Integer && literal.a == 0 then {
            let value, ok = parse.unsigned (types.spelling s literal) 0xffffffffffffffff
            result = number value minus
            if !ok || !valid result kind then types.fail t "integer constant overflow"
          } else if n.kind == parse.Unary && s.input.tokens[int n.token].kind == lex.Minus then id = n.a else types.fail t "expected an integer constant"
        }
        parse.Name => {
          let index = declaration s n
          if index < 0 then {
            types.fail t "expected an integer constant"
            return 0
          }
          let item = t.values[index]
          if item.state == 1 then types.fail t "constant contains itself" else if item.state == 2 then result = Integer { item.magnitude, item.negative } else {
            let decl = s.nodes[int s.definitions[index].node]
            kind = scalar s decl.a
            if decl.kind != parse.Constant || maximum kind == 0 then {
              types.fail t "expected an integer constant"
              return 0
            }
            t.values[index].state = 1
            frame.member = index
            id = decl.b
          }
        }
        parse.Binary => id = n.a
        _ => types.fail t "expected an integer constant"
      }
      if id != 0 then {
        if depth == stack.len then push stack frame else stack[depth] = frame
        depth = depth + 1
        continue
      }
    }
    if t.error.len != 0 then return 0
    if depth == 0 then {
      if result.negative == 0 && result.magnitude > 0 && result.magnitude <= 0xffffffff then return u32 result.magnitude
      types.fail t "expected a positive count"
      return 0
    }
    depth = depth - 1
    let frame = stack[depth]
    let n = s.nodes[int frame.id]
    if n.kind == parse.Name then {
      t.values[frame.member] = Entry { result.magnitude, result.negative, 2 }
      kind = frame.kind
      continue
    }
    if n.kind == parse.Unary then result = number result.magnitude (1 - result.negative) else if !frame.right then {
      stack[depth].left = result
      stack[depth].right = true
      depth = depth + 1
      id = n.b
      continue
    } else result = combine t kind s.input.tokens[int n.token].kind frame.left result
    if !valid result kind then types.fail t "integer constant overflow"
  }
  0
}
