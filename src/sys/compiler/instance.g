-- Resolve a call against its declaration before erasing type names.
-- Variable numbers are local to a signature. Only a fully bound
-- signature can enter the queue of bodies to check.
type Function = rec
  member u32,
  bindings arr 8 u32,
  signature u32,
  next u32

type Queue = rec buckets arr 4096 u32, functions buffer Function

fn require q ref Queue, t ref types.Table, f Function -> u32 = {
  var slot = int f.member
  for ty in f.bindings { slot = (slot * 131 + int ty) % q.buckets.len }
  var id = q.buckets[slot]
  while id != 0 {
    let other = q.functions[int id - 1]
    if other.member == f.member then {
      var same = true
      for i in 0..f.bindings.len { if other.bindings[i] != f.bindings[i] then same = false }
      if same then return id
    }
    id = other.next
  }
  if q.functions.len == 65535 then {
    types.fail t "too many function instances"
    return 0
  }
  var entry = f
  entry.next = q.buckets[slot]
  push q.functions entry
  q.buckets[slot] = u32 q.functions.len
  u32 q.functions.len
}

type Pair = rec pattern u32, actual u32

-- A value can be wrapped in an option. Under a type constructor
-- the representation is fixed, including the nominal declaration of
-- each element and the count of each fixed array or bounded buffer.
fn unify t ref types.Table, f ref Function, pattern u32, actual u32 -> bool = {
  var work = arr 65 Pair
  work[0] = Pair { pattern, actual }
  var top = 1
  var whole = true
  while top != 0 {
    top = top - 1
    let pair = work[top]
    if pair.pattern == pair.actual then continue
    if pair.pattern == 0 || pair.actual == 0 then return false
    let x = t.items[int pair.pattern]
    let y = t.items[int pair.actual]
    if x.kind == types.Variable then {
      let old = f.bindings[int x.a]
      if old == 0 then f.bindings[int x.a] = pair.actual else if old != pair.actual then return false
      continue
    }
    if whole && x.kind == types.Optional && y.kind != types.Optional then {
      work[top] = Pair { x.a, pair.actual }
      top = top + 1
      continue
    }
    if whole && x.kind == types.Packed && y.kind == types.Named then {
      work[top] = Pair { x.a, pair.actual }
      top = top + 1
      whole = false
      continue
    }
    if whole && (x.kind == types.Slice || x.kind == types.View) then {
      let base = through t pair.actual
      if !sized base.kind || x.kind == types.View && base.kind == types.Slice then return false
      work[top] = Pair { x.a, base.a }
      top = top + 1
      whole = false
      continue
    } else if x.kind != y.kind then return false
    if (x.kind == types.Prog || x.kind == types.Program) && t.items[int y.a].kind == types.Unit then return false
    whole = false
    if x.kind == types.Named then {
      if x.a != y.a then return false
      work[top] = Pair { x.b, y.b }
    } else {
      if x.kind == types.Alias || x.kind == types.Cap then return false
      if x.kind == types.List || x.kind == types.Function then {
        if top + 1 == work.len then return false
        work[top] = Pair { x.b, y.b }
        top = top + 1
      } else if x.b != y.b then return false
      work[top] = Pair { x.a, y.a }
    }
    top = top + 1
  }
  true
}

fn save stack ref buffer T, top int, item T -> int = {
  if top == stack.len then push stack item else stack[top] = item
  top + 1
}

-- Rebuild only the paths to variables. Partly bound parameters
-- supply literal context only once all their variables are known.
type Part = rec id u32, left u32, right bool

fn subst t ref types.Table, f ref Function, root u32 -> u32 = {
  var path = buffer Part
  var depth = 0
  var id = root
  while t.error.len == 0 {
    let x = t.items[int id]
    if x.kind == types.Variable then {
      let ty = f.bindings[int x.a]
      if ty != 0 then id = ty
    } else if x.variable then {
      let named = x.kind == types.Named || x.kind == types.Alias
      depth = save path depth Part { id, x.a, named }
      id = if named then x.b else x.a
      continue
    }
    while depth != 0 {
      let last = depth - 1
      let part = path[last]
      let parent = t.items[int part.id]
      if !part.right && (parent.kind == types.List || parent.kind == types.Function) then {
        path[last].left = id
        path[last].right = true
        id = parent.b
        break
      }
      depth = last
      id = if part.right then types.intern t parent.kind part.left id else types.intern t parent.kind id parent.b
    }
    if depth == 0 then return id
  }
  0
}

type Frame = rec
  node u32,
  arg u32,
  param u32,
  mark int,
  fields u32,
  given arr 4 u64,
  call Function

-- A field can introduce a named scalar before that name has
-- appeared in a signature. Resolve it before the next literal.
fn field_type t ref types.Table, tree ref types.Source, f parse.Node, bindings u32 -> u32 = {
  let start = t.items.len
  let ty = types.read t tree f.a bindings
  types.normalize t tree start
  ty
}

-- Each completed type is visited once even when several fields
-- share the same nested record. Only the zero variant contributes.
type Zero = rec ty u32, field u32

fn has_zero t ref types.Table, tree ref types.Source, root u32 -> bool = {
  var stack = arr 65 Zero
  var depth = 0
  var id = root
  while t.error.len == 0 {
    if depth == stack.len then return false
    let x = t.items[int id]
    if !x.zero then {
      match x.kind {
        types.Int | types.Byte | types.Float | types.Bool | types.I8 | types.I16 | types.I32 | types.U16 | types.U32 | types.U64 | types.F32 | types.Optional | types.Array | types.Bound | types.Buffer | types.Slice | types.Object | types.Prog => { }
        types.Fixed | types.Packed => {
          stack[depth] = Zero { id, 0 }
          depth = depth + 1
          id = x.a
          continue
        }
        types.Alias => {
          id = x.plain
          continue
        }
        types.Named => {
          let body = tree.nodes[int tree.nodes[int x.a].a]
          var head = body.a
          if body.kind == parse.Enumeration then {
            if body.b != 0 then {
              while head != 0 {
                let v = tree.nodes[int head]
                let tag, ok = parse.unsigned (types.spelling tree tree.nodes[int v.b]) 0xffffffffffffffff
                if !ok then return false
                if tag == 0 then break
                head = v.next
              }
            }
            if head == 0 then return false
            head = tree.nodes[int head].a
          }
          stack[depth] = Zero { id, head }
          depth = depth + 1
        }
        _ => return false
      }
    }
    loop {
      if depth == 0 then return true
      let frame = stack[depth - 1]
      if frame.field != 0 then {
        let f = tree.nodes[int frame.field]
        stack[depth - 1].field = f.next
        id = field_type t tree f t.items[int frame.ty].b
        break
      }
      t.items[int frame.ty].zero = true
      depth = depth - 1
    }
  }
  false
}

-- The name identifies the field list. Its owner supplies both the
-- type parameters and the nominal result, also for an enum variant.
fn construct t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, expected u32 = {
  let token = tree.refs[int n.token]
  if token == 0 || token >= 0x80000000 then {
    types.fail t "expected a constructor"
    return
  }
  let def = tree.definitions[types.member tree.definitions (token - 1)].node
  let decl = tree.nodes[int def]
  let body = tree.nodes[int decl.a]
  if decl.kind != parse.Type then {
    types.fail t "expected a type"
    return
  }
  var fields = body.a
  if body.kind == parse.Enumeration then {
    while fields != 0 && tree.nodes[int fields].token != token - 1 {
      fields = tree.nodes[int fields].next
    }
    if fields == 0 then {
      types.fail t "expected a variant"
      return
    }
    fields = tree.nodes[int fields].a
  } else if body.kind != parse.Record then {
    types.fail t "expected a record"
    return
  }
  if n.kind == parse.Name && (body.kind != parse.Enumeration || fields != 0) then {
    types.fail t "expected a variant without fields"
    return
  }
  let count = boot.count tree fields
  if count > 256 then {
    types.fail t "more than 256 fields"
    return
  }
  if n.kind == parse.Construct && n.a != 0 && tree.nodes[int n.a].kind != parse.Named && boot.count tree n.a != count then {
    types.fail t "wrong number of fields"
    return
  }
  var params = buffer 8 u32
  for i in 0..int (boot.count tree decl.b) { push params (types.intern t types.Variable (u32 i) 0) }
  let vars = types.list_of t params[0..params.len]
  frame.call.signature = types.intern t types.Named def vars
  var want = t.items[int expected]
  for _ in 0..2 {
    if want.kind == types.Optional || want.kind == types.Packed then want = t.items[int want.a]
  }
  if want.kind == types.Named && want.a == def then { let _ = unify t frame.call vars want.b }
  frame.fields = fields
  if n.kind == parse.Construct then frame.arg = n.a
}

fn next_field t ref types.Table, tree ref types.Source, frame ref Frame -> u32 = {
  let a = tree.nodes[int frame.arg]
  let named = a.kind == parse.Named
  if named != (tree.nodes[int tree.nodes[int frame.node].a].kind == parse.Named) then {
    types.fail t "mixed field syntax"
    return 0
  }
  var field = frame.fields
  var i = 0
  while field != 0 {
    let f = tree.nodes[int field]
    if named && lex.same (types.spelling tree f) (types.spelling tree a) || !named && i == frame.mark then {
      let bit = u64 1 << u64 (i % 64)
      if frame.given[i / 64] & bit != 0 then types.fail t "duplicate field"
      if f.flags & 2 != 0 then types.fail t "deprecated field"
      frame.given[i / 64] = frame.given[i / 64] | bit
      frame.mark = frame.mark + 1
      frame.param = field_type t tree f t.items[int frame.call.signature].b
      return if named then a.a else frame.arg
    }
    i = i + 1
    field = f.next
  }
  types.fail t "unknown field"
  0
}

fn constructed t ref types.Table, tree ref types.Source, frame ref Frame -> u32 = {
  let ty = subst t frame.call frame.call.signature
  if t.items[int ty].variable then {
    types.fail t "unbound type variable"
    return 0
  }
  var field = frame.fields
  var i = 0
  while field != 0 && t.error.len == 0 {
    let f = tree.nodes[int field]
    if frame.given[i / 64] & u64 1 << u64 (i % 64) == 0 then {
      let ft = field_type t tree f t.items[int ty].b
      if !has_zero t tree ft then types.fail t "missing field without a zero value"
    }
    i = i + 1
    field = f.next
  }
  ty
}

-- Unwrap only the outer name. The normalized type would also
-- erase names inside it, including the element a generic binds.
fn outer t ref types.Table, ty u32 -> types.Type = {
  let x = t.items[int ty]
  if x.kind != types.Alias then return x
  let base = t.items[int x.first]
  if base.kind == types.Alias then t.items[int x.plain] else base
}

fn through t ref types.Table, ty u32 -> types.Type = {
  let x = outer t ty
  if x.kind == types.Ref then outer t x.a else x
}

fn sized k types.Kind -> bool = k == types.Fixed || k == types.Bound || k == types.Array || k == types.Buffer || k == types.View || k == types.Slice

-- Reading a stored link exposes a reference to the element.
fn read_type t ref types.Table, ty u32 -> u32 = {
  let x = t.items[int ty]
  if x.kind == types.Link then return types.intern t types.Ref x.a 0
  if x.kind == types.Optional && t.items[int x.a].kind == types.Link then {
    let elem = types.intern t types.Ref t.items[int x.a].a 0
    return types.intern t types.Optional elem 0
  }
  ty
}

fn field t ref types.Table, tree ref types.Source, base u32, name str -> u32 = {
  let x = through t base
  if sized x.kind && lex.same name "len" then return types.intern t types.Int 0 0
  if x.kind != types.Named then {
    types.fail t "expected a record"
    return 0
  }
  let body = tree.nodes[int tree.nodes[int x.a].a]
  if body.kind == parse.Record then {
    var id = body.a
    while id != 0 {
      let n = tree.nodes[int id]
      if lex.same (types.spelling tree n) name then return read_type t (field_type t tree n x.b)
      id = n.next
    }
  }
  types.fail t "unknown field"
  0
}

fn result t ref types.Table, signature u32 -> u32 = {
  let results = t.items[int signature].b
  if results == 0 then return types.intern t types.Unit 0 0
  let first = t.items[int results]
  if first.b != 0 then types.fail t "multiple results not supported"
  first.a
}

fn literal t ref types.Table, tree ref types.Source, n parse.Node, expected u32 -> u32 = {
  if n.a != 0 then {
    types.fail t "unit literal not supported"
    return 0
  }
  var target = expected
  if t.items[int target].kind == types.Optional then target = t.items[int target].a
  let kind = (outer t target).kind
  var limit = fold.maximum kind
  if kind == types.Float || kind == types.F32 then limit = 0xffffffffffffffff else if limit == 0 then {
    target = types.intern t types.Int 0 0
    limit = fold.maximum types.Int
  }
  let _, ok = parse.unsigned (types.spelling tree n) limit
  if !ok then types.fail t "integer literal out of range"
  target
}

fn empty t ref types.Table, tree ref types.Source, node u32 -> u32 = {
  let start = t.items.len
  let ty = types.read t tree node 0
  types.normalize t tree start
  let kind = t.items[int ty].kind
  if kind == types.Array then types.fail t "array needs a count"
  if kind == types.Fixed && !has_zero t tree ty then types.fail t "array element has no zero value"
  ty
}

fn discard t ref types.Table, value u32 = {
  let k = (outer t value).kind
  if k == types.Bool || k == types.Optional then types.fail t "discarded result"
}

-- An instance can use a type letter in a value such as buffer T.
-- Nested calls replace the signature reader's temporary token list.
fn body q ref Queue, t ref types.Table, tree ref types.Source, fnc Function = {
  var locals = arr 4096 u32
  var count = 0
  var param = t.items[int fnc.signature].a
  while param != 0 {
    let item = t.items[int param]
    locals[count] = item.a
    count = count + 1
    param = item.b
  }
  let decl = tree.nodes[int tree.definitions[int fnc.member].node]
  for i in 0..t.letters.len { t.letters[i] = 0 }
  if fnc.bindings[0] != 0 then {
    let _ = types.declared t tree decl
    for i in 0..t.variables.len {
      let name = parse.spelling tree.input (int t.variables[i])
      if name.len == 1 && lex.upper name[0] then t.letters[int name[0] - 65] = fnc.bindings[i]
    }
  }
  var readonly = false
  var id = decl.c
  var stack = buffer Frame
  var depth = 0
  var value = u32 0
  var context = result t fnc.signature
  while t.error.len == 0 {
    if id != 0 then {
      readonly = false
      let n = tree.nodes[int id]
      var frame = Frame { node = id }
      id = 0
      match n.kind {
        parse.Name => {
          let slot = tree.refs[int n.token]
          if slot != 0 && slot < 0x80000000 then {
            construct t tree frame n context
            value = constructed t tree frame
          } else if slot <= 0x80000000 || slot - 0x80000000 > u32 count then {
            types.fail t "expected a local"
            return
          } else value = locals[int (slot - 0x80000001)]
        }
        parse.Field | parse.Index => {
          depth = save stack depth frame
          id = n.a
          context = 0
          continue
        }
        parse.String => {
          let elem = types.intern t types.Byte 0 0
          value = types.intern t types.Slice elem 0
        }
        parse.Boolean => value = types.intern t types.Bool 0 0
        parse.Integer => value = literal t tree n context
        parse.Construct => {
          construct t tree frame n context
          depth = save stack depth frame
          value = 0
        }
        parse.Call => {
          let head = tree.nodes[int n.a]
          let token = tree.refs[int head.token]
          let word = types.spelling tree head
          if head.kind == parse.Name && token == 0 && (lex.same word "arr" || lex.same word "buffer") then {
            value = empty t tree frame.node
          } else {
            if head.kind != parse.Name && head.kind != parse.Field || token == 0 || token >= 0x80000000 then {
              types.fail t "expected a direct function call"
              return
            }
            let i = types.member tree.definitions (token - 1)
            let callee = tree.nodes[int tree.definitions[i].node]
            if callee.kind != parse.Function || callee.c == 0 then {
              types.fail t "expected a function body"
              return
            }
            frame.call.member = u32 i
            frame.call.signature = types.declared t tree callee
            frame.arg = n.b
            frame.param = t.items[int frame.call.signature].a
            depth = save stack depth frame
            value = 0
          }
        }
        parse.Block => {
          if n.a != 0 then {
            types.fail t "parameterized block outside call"
            return
          }
          value = types.intern t types.Unit 0 0
          if n.b != 0 then {
            frame.mark = count
            frame.arg = n.b
            frame.param = context
            depth = save stack depth frame
            id = n.b
            if tree.nodes[int id].next != 0 then context = 0
            continue
          }
        }
        parse.Let => {
          if tree.nodes[int n.a].next != 0 then types.fail t "multiple bindings not supported"
          depth = save stack depth frame
          id = n.b
          context = 0
          continue
        }
        _ => types.fail t "unsupported expression in specialization"
      }
    }
    if t.error.len != 0 then return
    if depth == 0 then {
      let expected = result t fnc.signature
      var check_result = Function { }
      if t.items[int expected].kind == types.Unit then discard t value else if !unify t check_result expected value then types.fail t "wrong function result"
      return
    }
    depth = depth - 1
    var frame = stack[depth]
    let n = tree.nodes[int frame.node]
    if n.kind != parse.Index && n.kind != parse.Field then readonly = false
    match n.kind {
      parse.Index => {
        let index = tree.nodes[int n.b]
        let range = index.kind == parse.Range
        if frame.param == 0 then {
          let base = through t value
          if !sized base.kind then {
            types.fail t "expected an array, buffer, view or slice"
            return
          }
          if base.kind == types.Slice || readonly then frame.mark = 1
          if range then {
            let kind = if frame.mark != 0 then types.Slice else types.View
            frame.param = types.intern t kind base.a 0
            frame.arg = index.b
            id = index.a
          } else {
            frame.param = read_type t base.a
            id = n.b
          }
        } else {
          if (outer t value).kind != types.Int then {
            types.fail t "index must be an int"
            return
          }
          id = frame.arg
          frame.arg = 0
          if id == 0 then {
            value = frame.param
            readonly = frame.mark != 0
          }
        }
        if id != 0 then {
          depth = save stack depth frame
          context = types.intern t types.Int 0 0
        }
      }
      parse.Field => value = field t tree value (types.spelling tree n)
      parse.Block => {
        frame.arg = tree.nodes[int frame.arg].next
        if frame.arg == 0 then {
          count = frame.mark
        } else {
          discard t value
          depth = save stack depth frame
          id = frame.arg
          context = if tree.nodes[int id].next == 0 then frame.param else 0
        }
      }
      parse.Let => {
        if t.items[int value].kind == types.Unit then {
          types.fail t "binding has no value"
          return
        }
        locals[count] = value
        count = count + 1
        value = types.intern t types.Unit 0 0
      }
      parse.Construct => {
        if value != 0 then {
          if t.items[int value].kind == types.Unit || !unify t frame.call frame.param value then {
            types.fail t "incompatible field"
            return
          }
          frame.arg = tree.nodes[int frame.arg].next
        }
        if frame.arg != 0 then {
          id = next_field t tree frame
          let wanted = subst t frame.call frame.param
          context = if t.items[int wanted].variable then u32 0 else wanted
          depth = save stack depth frame
        } else value = constructed t tree frame
      }
      parse.Call => {
        if value != 0 then {
          let item = t.items[int frame.param]
          if t.items[int value].kind == types.Unit || !unify t frame.call item.a value then {
            types.fail t "incompatible argument"
            return
          }
          frame.param = item.b
          frame.arg = tree.nodes[int frame.arg].next
        }
        if frame.param == 0 != (frame.arg == 0) then {
          types.fail t "wrong number of arguments"
          return
        }
        if frame.arg != 0 then {
          if tree.nodes[int frame.arg].kind == parse.Block then {
            types.fail t "block argument not supported"
            return
          }
          let wanted = subst t frame.call t.items[int frame.param].a
          context = if t.items[int wanted].variable then u32 0 else wanted
          id = frame.arg
          depth = save stack depth frame
        } else {
          let sig = subst t frame.call frame.call.signature
          if t.items[int sig].variable then {
            types.fail t "unbound type variable"
            return
          }
          frame.call.signature = sig
          let _ = require q t frame.call
          value = result t sig
        }
      }
      _ => types.fail t "invalid expression frame"
    }
  }
}

fn check q ref Queue, t ref types.Table, tree ref types.Source, root int = {
  let decl = tree.nodes[int tree.definitions[root].node]
  let signature = types.declared t tree decl
  if t.items[int signature].variable then {
    types.fail t "generic entry"
    return
  }
  let _ = require q t { member = u32 root, signature = signature }
  var i = 0
  while i < q.functions.len && t.error.len == 0 {
    let f = q.functions[i]
    body q t tree f
    i = i + 1
  }
}
