-- Integers keep a separate sign so both -2^63 and 2^64-1 fit.
-- Floating constants keep all 64 bits together, including signed zero.
-- The declaration type determines which representation to use.
type Number = rec magnitude u64, negative u32

const NEW byte = 0
const FOLDED byte = 1
const VISITED byte = 2
const SIGNATURE byte = 3

-- A type records whether placement has visited its declaration.
-- Keep each mapped entry at 16 bytes.
type Entry = rec
  magnitude u64,
  negative u32,
  state byte,
  mark byte,
  placement u16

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
fn floating kind types.Kind -> bool = kind == types.Float || kind == types.F32

fn valid value Number, kind types.Kind -> bool = {
  if floating kind then return true
  let limit = maximum kind
  if value.negative == 0 then return value.magnitude <= limit
  signed kind && value.magnitude <= limit + 1
}

fn number value u64, negative u32 -> Number = Number { value, (if value == 0 then u32 0 else negative) }

fn calculate t ref types.Table, op lex.Kind, a float, b float -> Number = {
  if (op == lex.Slash || op == lex.Percent) && b == 0 then {
    types.fail t "division by zero"
    return Number { }
  }
  let result = match op {
    lex.Plus => a + b
    lex.Minus => a - b
    lex.Star => a * b
    lex.Slash => a / b
    lex.Percent => decimal.remainder a b
    _ => {
      types.fail t "expected a floating point operator"
      return Number { }
    }
  }
  let bits = decimal.bits result
  if bits & 0x7fffffffffffffff == 0x7ff0000000000000 then types.fail t "floating constant overflow"
  Number { bits, 0 }
}

fn combine t ref types.Table, kind types.Kind, op lex.Kind, x Number, y Number -> Number = {
  let a = x.magnitude
  let b = y.magnitude
  if floating kind then return calculate t op (decimal.value a) (decimal.value b)
  let negative = x.negative ^ y.negative
  match op {
    lex.Plus | lex.Minus => {
      let same_sign = negative == 0
      if same_sign == (op == lex.Plus) then {
        if a <= 0xffffffffffffffff - b then return number (a + b) x.negative
      } else if a >= b then return number (a - b) x.negative else return number (b - a) (1 - x.negative)
    }
    lex.Star => { if b == 0 || a <= 0xffffffffffffffff / b then return number (a * b) negative }
    lex.Slash | lex.Percent => {
      if b == 0 then {
        types.fail t "division by zero"
        return Number { }
      }
      if x.negative != 0 && y.negative != 0 && a == 0x8000000000000000 && b == 1 then {
        types.fail t "integer constant overflow"
        return Number { }
      }
      if op == lex.Slash then return number (a / b) negative
      return number (a % b) x.negative
    }
    lex.Bar | lex.Amp | lex.Caret | lex.Shl | lex.Shr => {
      if signed kind then {
        types.fail t "expected an unsigned integer"
        return Number { }
      }
      if op == lex.Bar then return number (a | b) 0
      if op == lex.Amp then return number (a & b) 0
      if op == lex.Caret then return number (a ^ b) 0
      let width = if kind == types.Byte then u64 8 else if kind == types.U16 then u64 16 else if kind == types.U32 then u64 32 else u64 64
      if b >= width then {
        types.fail t "shift exceeds integer width"
        return Number { }
      }
      if op == lex.Shl then return number (a << b & maximum kind) 0
      return number (a >> b) 0
    }
    _ => types.fail t "expected an integer operator"
  }
  types.fail t "integer constant overflow"
  Number { }
}

fn declaration s ref types.Source, n parse.Node -> int = {
  let ref_token = s.refs[int n.token]
  if ref_token == 0 || ref_token >= 0x80000000 then return -1
  types.member s.definitions (ref_token - 1)
}

-- A scalar used by a count can be reached before its declaration.
-- Check the same restrictions on named types on either path.
fn check_alias t ref types.Table, s ref types.Source, d parse.Node, body parse.Node = {
  if d.b != 0 then {
    types.fail t "a named type takes no parameters"
    return
  }
  if body.kind == parse.NamedType then {
    types.fail t "a named type is no second name"
    return
  }
  if body.kind != parse.Constructor || !lex.same (types.spelling s body) "point" then return
  let span = s.nodes[int body.a]
  if span.kind == parse.NamedType && span.b == 0 then {
    let index = declaration s span
    if index >= 0 then {
      let def = s.nodes[int s.definitions[index].node]
      let base = s.nodes[int def.a]
      if def.kind == parse.Type && def.b == 0 && base.kind == parse.Primitive then {
        let k = types.scalar (types.spelling s base)
        if maximum k != 0 || k == types.F32 || k == types.Float then return
      }
    }
  }
  types.fail t "a point needs a named numeric span"
}

-- An integer point has the scalar representation of its named span.
fn scalar t ref types.Table, s ref types.Source, ty u32, active int, unit bool -> types.Kind = {
  var n = s.nodes[int ty]
  for level in 0..2 {
    if n.kind != parse.NamedType then break
    let index = declaration s n
    if index < 0 then return types.Invalid
    let token = n.token
    let d = s.nodes[int s.definitions[index].node]
    if d.kind != parse.Type then return types.Invalid
    n = s.nodes[int d.a]
    if n.kind == parse.Record || n.kind == parse.Enumeration then return types.Invalid
    if t.values[index].state == NEW then {
      check_alias t s d n
      if t.error.len != 0 then return types.Invalid
      if active + level >= 64 then {
        t.member = u32 (types.member s.definitions token)
        t.statement = 0
        types.reject t 4 "definitions nest deeper than 64"
        return types.Invalid
      }
      t.values[index].state = VISITED
    }
    if n.kind == parse.Constructor && lex.same (types.spelling s n) "point" then {
      if unit then {
        types.fail t "a point is not a unit"
        return types.Invalid
      }
      n = s.nodes[int n.a]
    }
  }
  if n.kind != parse.Primitive then return types.Invalid
  types.scalar (types.spelling s n)
}

-- Cancel each decimal place before multiplying. An exact integer
-- result may fit even if the unreduced product would overflow.
fn scale t ref types.Table, text str, unit Number, kind types.Kind -> Number = {
  if floating kind then return calculate t lex.Star (decimal.value unit.magnitude) (decimal.value (decimal.read text))
  var end = text.len
  for i in 0..text.len {
    if text[i] == 46 then {
      while end > i + 1 && text[end - 1] == 48 { end = end - 1 }
      break
    }
  }
  var digits = u64 0
  var places = 0
  for i in 0..end {
    if text[i] == 46 then {
      places = end - i - 1
      continue
    }
    let d = u64 (text[i] - 48)
    if digits > (0xffffffffffffffff - d) / 10 || places > 18 then {
      types.fail t "too many digits in unit literal"
      return Number { }
    }
    digits = digits * 10 + d
  }
  var factor = unit.magnitude
  for _ in 0..places {
    for i in 0..2 {
      let divisor = if i == 0 then u64 2 else u64 5
      if factor % divisor == 0 then factor = factor / divisor else if digits % divisor == 0 then digits = digits / divisor else {
        types.fail t "unit literal is not whole"
        return Number { }
      }
    }
  }
  if factor != 0 && digits > 0xffffffffffffffff / factor then {
    types.fail t "integer constant overflow"
    return Number { }
  }
  number (digits * factor) unit.negative
}

type Frame = rec
  id u32,
  kind types.Kind,
  member int,
  right bool,
  negate bool,
  left Number

-- A constant can be referenced from both sides of a long expression.
-- Each declaration is evaluated once. A second visit while evaluating
-- it is a cycle, including through a different declaration.
-- The enclosing definitions also occupy slots in the depth limit.
-- Arithmetic frames and completed constants do not consume slots.
-- A nonliteral must survive the first negation even if the
-- remaining signs would restore its original value.
-- Keep the active chain local. A failed probe for a unit or
-- count cannot leave an unfinished cycle in the ordered check.
-- A lowercase constant can only follow a number. Check its use
-- before reusing a value folded at another site.
fn numeric t ref types.Table, s ref types.Source, start u32, enclosing int, expected types.Kind, operand bool -> Number = {
  var stack = buffer Frame
  var depth = 0
  var active = enclosing
  var chain = arr 64 u16
  var id = start
  var kind = expected
  var result = Number { }
  while t.error.len == 0 {
    if id != 0 then {
      let n = s.nodes[int id]
      var frame = Frame { id = id, kind = kind }
      id = 0
      match n.kind {
        parse.Integer | parse.Decimal | parse.Unary => {
          var inner = frame.id
          var literal = n
          var minus = u32 0
          while literal.kind == parse.Unary && s.input.tokens[int literal.token].kind == lex.Minus {
            minus = 1 - minus
            inner = literal.a
            literal = s.nodes[int inner]
          }
          if literal.kind == parse.Integer && literal.a == 0 then {
            let value, ok = parse.unsigned (types.spelling s literal) 0xffffffffffffffff
            if !ok then types.fail t "integer constant overflow"
            if floating kind then {
              result = Number { decimal.bits (float value) | u64 minus << 63, 0 }
            } else {
              result = number value minus
              if minus != 0 && !signed kind || !valid result kind then types.fail t "integer constant overflow"
            }
          } else if literal.kind == parse.Decimal && literal.a == 0 && floating kind then {
            result = Number { decimal.read (types.spelling s literal) | u64 minus << 63, 0 }
          } else if inner != frame.id then {
            frame.negate = minus != 0
            id = inner
          } else if n.a != 0 && (operand || depth != 0) && (n.kind == parse.Integer || n.kind == parse.Decimal) then id = n.a else types.fail t "expected an integer constant"
        }
        parse.Name | parse.Constant => {
          if n.kind == parse.Name && s.input.tokens[int n.token].kind != lex.Upper then {
            let parent = if depth == 0 then parse.Node { } else s.nodes[int stack[depth - 1].id]
            if parent.kind != parse.Integer && parent.kind != parse.Decimal || parent.a != frame.id then {
              types.fail t "a unit must follow a number"
              return Number { }
            }
          }
          let index = if n.kind == parse.Constant then types.member s.definitions n.token else declaration s n
          if index < 0 then {
            types.fail t "expected an integer constant"
            return Number { }
          }
          let item = t.values[index]
          let decl = s.nodes[int s.definitions[index].node]
          if decl.kind != parse.Constant then {
            types.fail t "expected an integer constant"
            return Number { }
          }
          let declared = scalar t s decl.a (active + 1) false
          if declared == types.Bool then {
            let value = s.nodes[int decl.b]
            if n.kind == parse.Name then types.fail t "expected an integer constant" else if value.kind == parse.Boolean then {
              let yes = s.input.tokens[int value.token].kind == lex.True
              t.values[index] = Entry { magnitude = (if yes then 1 else 0), state = FOLDED, mark = item.mark }
            }
            return Number { }
          }
          if n.kind == parse.Name && floating declared != floating kind then {
            types.fail t "incompatible constant initializer"
            return Number { }
          }
          if item.state == FOLDED then result = Number { item.magnitude, item.negative } else {
            kind = declared
            if maximum kind == 0 && !floating kind then {
              if n.kind == parse.Constant then return Number { }
              types.fail t "expected an integer constant"
              return Number { }
            }
            for i in enclosing..active {
              if chain[i] == u16 index then {
                types.fail t "constant contains itself"
                return Number { }
              }
            }
            if active >= chain.len then {
              if active > enclosing then {
                t.member = u32 chain[active - 1]
                t.statement = 1
              }
              types.reject t 4 "definitions nest deeper than 64"
              return Number { }
            }
            chain[active] = u16 index
            active = active + 1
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
    if t.error.len != 0 then return Number { }
    if depth == 0 then return result
    depth = depth - 1
    let frame = stack[depth]
    let n = s.nodes[int frame.id]
    if n.kind == parse.Name || n.kind == parse.Constant then {
      if !valid result kind then {
        types.fail t "integer constant overflow"
        return Number { }
      }
      active = active - 1
      t.values[frame.member] = Entry { result.magnitude, result.negative, FOLDED, t.values[frame.member].mark, 0 }
      kind = frame.kind
      continue
    }
    if n.kind == parse.Integer || n.kind == parse.Decimal then {
      let index = declaration s s.nodes[int n.a]
      if index < 0 then {
        types.fail t "expected a unit constant"
        return Number { }
      }
      let unit = scalar t s s.nodes[int s.definitions[index].node].a active true
      if t.error.len != 0 then return Number { }
      result = scale t (types.spelling s n) result unit
      if !valid result unit || !valid result kind then types.fail t "integer constant overflow"
      continue
    }
    if n.kind == parse.Unary then {
      if floating kind then {
        if frame.negate then result.magnitude = result.magnitude ^ 0x8000000000000000
        continue
      }
      let negated = number result.magnitude (1 - result.negative)
      if !valid negated kind then types.fail t "integer constant overflow"
      if frame.negate then result = negated
      continue
    }
    if !frame.right then {
      stack[depth].left = result
      stack[depth].right = true
      depth = depth + 1
      id = n.b
      continue
    }
    result = combine t kind s.input.tokens[int n.token].kind frame.left result
    if !valid result kind then types.fail t "integer constant overflow"
  }
  Number { }
}

fn count t ref types.Table, s ref types.Source, start u32, enclosing int -> u32 = {
  let result = numeric t s start enclosing types.U32 false
  if t.error.len != 0 || s.nodes[int start].kind == parse.Constant then return 0
  if result.negative == 0 && result.magnitude > 0 && result.magnitude <= 0xffffffff then return u32 result.magnitude
  if enclosing == 0 && !t.pattern && t.statement != 0 then t.code = 10
  types.fail t "expected a positive count"
  0
}

-- Counts depend on the order declarations first need one another.
-- Check them once in the written type, before concrete field expansion
-- can reorder or repeat them. Visit type arguments before their owner.
-- Initializer dependencies are declaration indices (at most 65534).
-- The high bit marks a count, field or variant in the same walk.
const FIELD u32 = 0x80000000

type Visit = rec
  node u32,
  depth int,
  alias bool,
  owner bool

fn enqueue stack ref buffer Visit, top int, step Visit -> int = {
  if step.node == 0 then return top
  if top == stack.len then push stack step else stack[top] = step
  top + 1
}

-- A record behind a named constructor waits for its own turn in
-- program order. Ordinary type arguments are needed immediately.
fn require t ref types.Table, s ref types.Source, node u32, depth int = walk_type t s node depth false

-- Replay the same demand order when checking initializer reads.
-- Binding order names a constructor before its arguments.
-- Finish dependencies before the enclosing declaration.
-- Sibling fields retain their written order.
-- A failed count in a type waits for the reads before it,
-- including its constant's initializer. Keep the original
-- depth check here, before a later use can cache the count.
-- A tag precedes its payload. A field follows its type,
-- including any declarations first reached through it.
fn walk_type t ref types.Table, s ref types.Source, node u32, depth int, reads bool = {
  if node == 0 then return
  var stack = buffer Visit
  push stack Visit { node, depth, false, false }
  var top = 1
  while top != 0 && t.error.len == 0 {
    top = top - 1
    let v = stack[top]
    let n = s.nodes[int v.node]
    var next = Visit { depth = v.depth, alias = v.alias }
    if v.owner && n.kind == parse.Parameter then {
      if reads then push t.reads (FIELD | v.node) else {
        let index = types.member s.definitions n.token
        if s.nodes[int s.definitions[index].node].kind == parse.Type then push t.pending v.node
      }
      continue
    }
    if v.owner then {
      let target = declaration s n
      if target < 0 || !reads && t.values[target].state == VISITED then continue
      next.node = s.definitions[target].node
      let d = s.nodes[int next.node]
      if d.kind != parse.Type then continue
      if reads then {
        let body = s.nodes[int d.a]
        if !v.alias || body.kind != parse.Record && body.kind != parse.Enumeration then instance.read_index t target
        continue
      }
    } else {
      if n.next != 0 && n.kind != parse.Type then {
        top = enqueue stack top Visit { n.next, v.depth, v.alias, false }
      }
      match n.kind {
        parse.Type => {
          let body = s.nodes[int n.a]
          let nominal = body.kind == parse.Record || body.kind == parse.Enumeration
          if v.alias && nominal then continue
          if v.depth == 64 then {
            types.fail t "definitions nest deeper than 64"
            return
          }
          if !reads then {
            let index = types.member s.definitions n.token
            if !nominal then check_alias t s n body
            t.values[index].state = VISITED
          }
          next = Visit { n.a, v.depth + 1, !nominal, false }
        }
        parse.NamedType | parse.FunctionType => {
          let tail = if n.kind == parse.NamedType then Visit { v.node, v.depth, v.alias, true } else Visit { n.b, v.depth, v.alias, false }
          top = enqueue stack top tail
          next.node = if n.kind == parse.NamedType then n.b else n.a
        }
        parse.Fixed => {
          if reads then {
            let length = s.nodes[int n.a]
            if length.kind == parse.Name then instance.read_data t s length true
            push t.reads (FIELD | v.node)
          } else {
            let _ = count t s n.a v.depth
            if t.error.len != 0 && t.code != 4 then {
              t.error = buffer 128 byte
              t.code = 0
              push t.pending v.node
            }
          }
          next.node = n.b
        }
        parse.Constructor => {
          if lex.same (types.spelling s n) "obj" then t.objects = true
          next.node = n.a
        }
        parse.Record | parse.Enumeration => next.node = n.a
        parse.Variant | parse.Parameter => {
          if n.kind == parse.Variant then {
            if reads then push t.reads (FIELD | v.node) else push t.pending v.node
          } else top = enqueue stack top Visit { v.node, v.depth, false, true }
          next.node = n.a
        }
        _ => { }
      }
    }
    top = enqueue stack top next
  }
}

-- Check a declaration at its first use. Calls queue bodies, whereas
-- a global initializer needs its operands before the next use.
type Action = enum#byte Check#0 | Signature#1 | Body#2 | Again#3

type Demand = rec
  member u32,
  depth int,
  action Action,
  site u32,
  parent u32

-- Keep the caller sites until the printer has selected a result.
-- Different results can lead back to different caller parameters.
fn trace path ref buffer resolve.Cursor, bodies slice Demand, sites slice bind.Call, caller u32 = {
  trim path
  var link_id = caller
  while link_id != 0 {
    let body = bodies[int link_id - 1]
    if body.site == 0 then break
    let site = sites[int body.site - 1]
    if site.first == site.end then break
    push path resolve.Cursor { first = site.first, end = site.end }
    link_id = body.parent
  }
  for j in 0..path.len / 2 {
    let tmp = path[j]
    path[j] = path[path.len - 1 - j]
    path[path.len - 1 - j] = tmp
  }
}

-- Without children the type checker reaches the overflowing
-- declaration in the middle of a body. Preserve any earlier error.
fn store_error t ref types.Table, s ref types.Source, member u32 = {
  if t.error.len != 0 then return
  t.member = member
  t.statement = 0
  let token = s.nodes[int s.definitions[int member].node].b
  if (parse.spelling s.input (int token)).len > 64 then types.reject t 4 "a storage namespace longer than 64 bytes" else types.reject t 4 "more than 31 bound storage namespaces"
}

-- A call needs the signature before its arguments.
-- Its body joins the queue after the argument calls.
-- Declarations are shared. A later call can select a different
-- printer for the same parameter, so replay only those sites.
-- Follow the formal back to the concrete caller, keeping
-- each intermediate projection for the printer selection.
-- Replay a call only when at least one parameter has a new
-- origin. Independent parameters never need a product of origins.
-- A replacement printer may call the same declaration with
-- another type. Only a repeated forwarding site along the
-- continuous argument path closes the cycle.
fn check t ref types.Table, s ref types.Source, r ref resolve.Scope, b ref bind.Bindings, snapshot_data ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, args slice bind.Argument, sites slice bind.Call, defer_errors bool = {
  var storage = buffer 31 u32
  var seen_args = buffer reach.Seen
  var applications = buffer u32
  var bodies = buffer Demand
  var path = buffer resolve.Cursor
  var cursor = 0
  var work = buffer Demand
  var top = 0
  for member in s.program {
    let seen = t.values[int member].state
    if seen != NEW && seen != SIGNATURE then continue
    let first = Demand { member = member }
    if work.len == 0 then push work first else work[0] = first
    top = 1
    while top != 0 || cursor < bodies.len {
      if t.error.len != 0 then return
      var depth = 0
      var index = 0
      var caller = u32 0
      var again = false
      if top != 0 then {
        top = top - 1
        var job = work[top]
        index = int job.member
        let state = t.values[index].state
        let d = s.definitions[index]
        if job.action == Body && job.site != 0 then {
          let site = sites[int job.site - 1]
          var replay = false
          if site.first != site.end then trace path bodies[0..bodies.len] sites job.parent
          for a in int site.first..int site.end {
            let arg = args[a]
            if arg.sources == 0 then continue
            if reach.observe snapshot_data b p r input args arg path[0..path.len] seen_args applications then replay = true
            if r.exhausted || seen_args.len > lex.MAX || applications.len > lex.MAX then {
              types.fail t "too many deferred arguments"
              return
            }
          }
          if state == VISITED && replay then {
            var repeated = false
            for frame in path { if frame.first == site.first then repeated = true }
            if repeated then continue
            job.action = Again
            push bodies job
            continue
          }
        }
        if state == VISITED || state == FOLDED || state == SIGNATURE && job.action == Signature then continue
        let n = s.nodes[int d.node]
        depth = if job.action == Signature then job.depth else job.depth + 1
        if depth > 64 then {
          if defer_errors && job.action == Check && (n.kind == parse.Constant || n.kind == parse.Global || n.kind == parse.Persist) then continue
          if job.action == Check && job.parent != 0 then {
            t.member = job.parent - 1
            t.statement = 1
            types.reject t 4 "definitions nest deeper than 64"
          } else types.fail t "definitions nest deeper than 64"
          return
        }
        match n.kind {
          parse.Type => {
            require t s d.node job.depth
            continue
          }
          parse.Constant => {
            if instance.byte_constant s n then {
              require t s n.a depth
              let _ = instance.string_type t s n
            } else {
              t.member = u32 index
              t.statement = 1
              let _ = count t s d.node job.depth
              if t.error.len != 0 then {
                if !defer_errors then return
                trim t.error
                t.code = 0
              }
              t.statement = 0
            }
            if t.values[index].state == FOLDED then continue
            t.values[index].state = VISITED
          }
          parse.Function => {
            if state == NEW then {
              require t s n.a depth
              require t s n.b depth
            }
            if job.action == Signature || job.action == Check && d.deferred then t.values[index].state = SIGNATURE else {
              t.values[index].state = VISITED
              if n.c != 0 then push bodies job
            }
            continue
          }
          parse.Global | parse.Persist => {
            t.values[index].state = VISITED
            require t s n.a depth
            if n.b == 0 then continue
            if n.kind == parse.Persist then {
              if t.store_limit != 0 then continue
              let name = parse.spelling s.input (int n.b)
              if name.len <= 64 then {
                if d.roles & resolve.LIVE == 0 then continue
                var known = false
                for token in storage {
                  if lex.same name (parse.spelling s.input (int token)) then known = true
                }
                if known then continue
                if storage.len < 31 then {
                  push storage n.b
                  continue
                }
                if r.with_children then {
                  t.excess_store = true
                  continue
                }
              }
              if defer_errors && !r.with_children && !t.excess_store then t.store_limit = u32 index + 1 else store_error t s (u32 index)
              continue
            }
          }
          _ => continue
        }
      } else {
        index = int bodies[cursor].member
        caller = u32 (cursor + 1)
        again = bodies[cursor].action == Again
        cursor = cursor + 1
      }
      let parent = s.definitions[index]
      var i = parent.count
      var end = int parent.end_call
      while i > 0 {
        while end > int parent.first_call && int sites[end - 1].after == i {
          end = end - 1
          let call = sites[end]
          if call.program && !r.with_children then continue
          var target = call.target
          if call.expression != 0 then {
            trace path bodies[0..bodies.len] sites caller
            let name = resolve.printer (resolve.value_kind r b snapshot_data p input { value = call.expression } args path[0..path.len] false 0)
            if r.exhausted then {
              types.fail t "too many printer projections"
              return
            }
            if name.len == 0 then continue
            let sym = bind.lookup b snapshot_data input name
            if sym.owner == 0 then continue
            target = sym.owner - 1
          } else if again then {
            var a = int call.first
            while a < int call.end && args[a].sources <= 1 { a = a + 1 }
            if a == int call.end then continue
          }
          let job = Demand { member = target, action = Body, site = u32 (end + 1), parent = caller }
          if top == work.len then push work job else work[top] = job
          top = top + 1
        }
        i = i - 1
        if again then continue
        let slot = b.edges[int parent.edge + i]
        let edge = b.edges[int parent.edge + int slot.written]
        if edge.roles & (resolve.LIVE | resolve.PROGRAM) == 0 then continue
        let kind = s.nodes[int s.definitions[int edge.target].node].kind
        if kind == parse.Function && edge.roles & (resolve.CALLED | resolve.PROGRAM) == 0 then continue
        if kind != parse.Function && edge.roles & resolve.LIVE == 0 then continue
        let declaring = if s.nodes[int parent.node].kind == parse.Constant then u32 (index + 1) else u32 0
        let job = Demand { member = edge.target, depth = depth, action = (if kind == parse.Function then Signature else Check), parent = declaring }
        if top == work.len then push work job else work[top] = job
        top = top + 1
      }
    }
  }
}

fn truth yes bool -> Number = Number { magnitude = (if yes then 1 else 0) }

fn compare op lex.Kind, a Number, b Number, kind types.Kind -> bool = {
  var less = false
  var equal = false
  if floating kind then {
    let x = decimal.value a.magnitude
    let y = decimal.value b.magnitude
    less = x < y
    equal = x == y
  } else {
    equal = a.negative == b.negative && a.magnitude == b.magnitude
    less = if a.negative != b.negative then a.negative != 0 else if a.negative == 0 then a.magnitude < b.magnitude else a.magnitude > b.magnitude
  }
  match op {
    lex.Eq => equal
    lex.Ne => !equal
    lex.Lt => less
    lex.Le => less || equal
    lex.Gt => !less && !equal
    _ => !less
  }
}

-- Follow the same first operand as the checker. A literal on the
-- left takes its type from a nonliteral on the right. Every numeric
-- operation in a comparison operand uses that scalar representation.
fn operands t ref types.Table, s ref types.Source, expr parse.Node -> types.Kind = {
  var n = expr
  loop {
    var id = n.a
    if resolve.literal s.nodes s.input id && !resolve.literal s.nodes s.input n.b then id = n.b
    n = s.nodes[int id]
    while n.kind == parse.Unary {
      if s.input.tokens[int n.token].kind == lex.Bang then return types.Bool
      n = s.nodes[int n.a]
    }
    if n.kind == parse.Binary then {
      let op = s.input.tokens[int n.token].kind
      if instance.comparison op || op == lex.And || op == lex.Or then return types.Bool
      continue
    }
    if n.kind == parse.Integer || n.kind == parse.Decimal then {
      if n.a == 0 then return if n.kind == parse.Decimal then types.Float else types.Int
      n = s.nodes[int n.a]
    }
    if n.kind != parse.Name then return types.Bool
    let index = declaration s n
    if index < 0 then return types.Bool
    return scalar t s s.nodes[int s.definitions[index].node].a 0 false
  }
}

-- Boolean expressions are checked before folding. A comparison
-- changes the result kind, keeping arithmetic in the operand type.
fn constant t ref types.Table, s ref types.Source, decl parse.Node = {
  if t.error.len != 0 || t.values[int t.member].state == FOLDED then return
  if scalar t s decl.a 0 false != types.Bool then {
    let _ = count t s s.definitions[int t.member].node 0
    if t.error.len != 0 && t.code == 0 then t.code = 10
    return
  }
  var stack = buffer Frame
  var depth = 0
  var id = decl.b
  var value = Number { }
  while t.error.len == 0 {
    if id != 0 then {
      let n = s.nodes[int id]
      let node = id
      id = 0
      match n.kind {
        parse.Name => {
          let i = declaration s n
          if i < 0 || s.nodes[int s.definitions[i].node].kind != parse.Constant then {
            types.reject t 10 "expected a constant"
            return
          }
          let item = t.values[i]
          if item.state != FOLDED then {
            types.reject t 10 "expected a scalar constant"
            return
          }
          value = Number { item.magnitude, item.negative }
        }
        parse.Boolean => value = truth (s.input.tokens[int n.token].kind == lex.True)
        parse.Unary | parse.Binary => {
          let op = s.input.tokens[int n.token].kind
          if instance.comparison op then {
            let kind = operands t s n
            if kind != types.Bool then {
              let left = numeric t s n.a 0 kind true
              let right = numeric t s n.b 0 kind true
              if t.error.len != 0 then {
                t.code = 10
                return
              }
              value = truth (compare op left right kind)
              continue
            }
          }
          depth = instance.save stack depth Frame { id = node }
          id = n.a
          continue
        }
        _ => {
          types.reject t 10 "expected a constant expression"
          return
        }
      }
    }
    if depth == 0 then {
      t.values[int t.member] = Entry { magnitude = value.magnitude, state = FOLDED }
      return
    }
    depth = depth - 1
    let frame = stack[depth]
    let n = s.nodes[int frame.id]
    let op = s.input.tokens[int n.token].kind
    if n.kind == parse.Unary then {
      value = truth (value.magnitude == 0)
    } else if !frame.right then {
      stack[depth].left = value
      stack[depth].right = true
      depth = depth + 1
      id = n.b
    } else if op == lex.And then value = truth (frame.left.magnitude != 0 && value.magnitude != 0) else if op == lex.Or then value = truth (frame.left.magnitude != 0 || value.magnitude != 0) else {
      value = truth (compare op frame.left value types.Bool)
    }
  }
}
