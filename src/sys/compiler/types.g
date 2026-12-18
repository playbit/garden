-- The type bytes are the checked hash encoding. Alias and List are
-- internal. Named types retain the declaration and argument list.
type Kind = enum#byte Invalid#0 | Unit#1 | Never#2 | Int#3 | Byte#4 | Float#5 | Bool#6 | I8#7 | I16#8 | I32#9 | U16#10 | U32#11 | U64#12 | F32#13 | Cell#14 | Named#15 | Fixed#16 | Array#17 | Bound#18 | Buffer#19 | View#20 | Ref#21 | Link#22 | Optional#23 | Packed#24 | Send#25 | Receive#26 | Task#27 | Cap#28 | Function#29 | Tuple#30 | Range#31 | Variable#32 | Prog#33 | Slice#34 | Object#35 | Opened#36 | Program#37 | Alias#38 | List#39

type Source = rec
  input parse.Input,
  nodes slice parse.Node,
  definitions slice snapshot.Definition,
  refs slice u32

type Type = rec
  kind Kind,
  a u32,
  b u32,
  next u32,
  first u32,
  count u32

type Table = rec buckets arr 4096 u32, error buffer 128 byte, items buffer Type

fn fail t ref Table, message str = {
  if t.error.len == 0 then { for c in message { push t.error c } }
}

fn intern t ref Table, kind Kind, a u32, b u32 -> u32 = {
  if kind == Invalid || t.error.len != 0 then return 0
  let slot = (int a * 4051 + int b * 67211 + int (byte kind) * 1399) % 4096
  var id = t.buckets[slot]
  while id != 0 {
    let x = t.items[int id]
    if x.kind == kind && x.a == a && x.b == b then return id
    id = x.next
  }
  if t.items.len == 65536 then {
    fail t "more than 65536 types"
    return 0
  }
  id = u32 t.items.len
  push t.items Type { kind = kind, a = a, b = b, next = t.buckets[slot] }
  t.buckets[slot] = id
  id
}

fn scalar word str -> Kind = {
  if lex.same word "int" then return Int
  if lex.same word "byte" then return Byte
  if lex.same word "float" then return Float
  if lex.same word "bool" then return Bool
  if lex.same word "i8" then return I8
  if lex.same word "i16" then return I16
  if lex.same word "i32" then return I32
  if lex.same word "u16" then return U16
  if lex.same word "u32" then return U32
  if lex.same word "u64" then return U64
  if lex.same word "f32" then return F32
  if lex.same word "cell" then return Cell
  Invalid
}

fn constructor name str -> Kind = {
  if lex.same name "arr" then return Array
  if lex.same name "buffer" then return Buffer
  if lex.same name "view" then return View
  if lex.same name "ref" then return Ref
  if lex.same name "link" then return Link
  if lex.same name "opt" then return Optional
  if lex.same name "packed" then return Packed
  if lex.same name "wchan" then return Send
  if lex.same name "rchan" then return Receive
  if lex.same name "task" then return Task
  if lex.same name "prog" then return Prog
  if lex.same name "slice" then return Slice
  if lex.same name "obj" then return Object
  if lex.same name "opened" then return Opened
  Invalid
}

fn capability word str -> u32 = {
  if lex.same word "Memory" then return 1
  if lex.same word "Channel" then return 2
  if lex.same word "Any" then return 3
  if lex.same word "Display" then return 4
  if lex.same word "Input" then return 5
  if lex.same word "Clipboard" then return 8
  if lex.same word "Space" then return 9
  if lex.same word "Mailbox" then return 10
  if lex.same word "Instance" then return 11
  0
}

-- Tokens are allocated in member order, even when namespaces are
-- parsed in a different order. A variant belongs to its enum's member.
fn owner s ref Source, token u32 -> u32 = {
  var lo = 0
  var hi = s.definitions.len
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    if s.definitions[mid].token <= int token then lo = mid else hi = mid
  }
  s.definitions[lo].node
}

fn spelling s ref Source, n parse.Node -> str = parse.spelling s.input (int n.token)

fn literal t ref Table, s ref Source, id u32, maximum u64 -> u64 = {
  var n = s.nodes[int id]
  for _ in 0..s.definitions.len + 1 {
    if n.kind == parse.Integer && n.a == 0 then {
      let value, ok = parse.unsigned (spelling s n) maximum
      if ok then return value
      break
    }
    if n.kind != parse.Name then break
    let target = s.refs[int n.token]
    if target == 0 || target >= 0x80000000 then break
    let d = s.nodes[int (owner s (target - 1))]
    if d.kind != parse.Constant then break
    n = s.nodes[int d.b]
  }
  fail t "expected an unsigned integer constant"
  0
}

type Frame = rec
  node u32,
  child u32,
  args arr 8 u32,
  count int,
  kind Kind,
  size u32

fn named t ref Table, s ref Source, frame ref Frame -> u32 = {
  let n = s.nodes[int frame.node]
  let target = s.refs[int n.token]
  if target == 0 || target >= 0x80000000 then {
    fail t "unbound type"
    return 0
  }
  let def = owner s (target - 1)
  let decl = s.nodes[int def]
  if decl.kind != parse.Type || decl.token != target - 1 then {
    fail t "expected a type"
    return 0
  }
  var arity = 0
  var arg = decl.b
  while arg != 0 {
    arity = arity + 1
    arg = s.nodes[int arg].next
  }
  if arity != frame.count then {
    fail t "wrong number of type arguments"
    return 0
  }
  var list = u32 0
  while arity > 0 {
    arity = arity - 1
    list = intern t List frame.args[arity] list
  }
  let body = s.nodes[int decl.a]
  let nominal = body.kind == parse.Record || body.kind == parse.Enumeration
  intern t (if nominal then Named else Alias) def list
}

-- Each pending syntax node waits for its element or type arguments.
-- Record and enum fields are expanded later, once per concrete type,
-- so a channel carrying its enclosing record closes a graph edge.
-- Packing only changes an enum that has payloads or implicit tags.
fn read t ref Table, s ref Source, start u32, bindings u32 -> u32 = {
  var frames = arr 64 Frame
  var depth = 0
  var id = start
  var result = u32 0
  while t.error.len == 0 {
    if id != 0 then {
      let n = s.nodes[int id]
      let word = spelling s n
      var f = Frame { node = id }
      id = 0
      match n.kind {
        parse.Primitive => {
          if lex.same word "str" then {
            let elem = intern t Byte 0 0
            result = intern t Slice elem 0
          } else if lex.same word "prog0" then {
            let elem = intern t Unit 0 0
            result = intern t Prog elem 0
          } else result = intern t (scalar word) 0 0
        }
        parse.NamedType => {
          let slot = s.refs[int n.token]
          if slot >= 0x80000000 then {
            var list = bindings
            var i = slot & 0x7fffffff
            while i > 1 && list != 0 {
              i = i - 1
              list = t.items[int list].b
            }
            if list == 0 || n.b != 0 then fail t "unbound type parameter" else result = t.items[int list].a
          } else if n.b == 0 then result = named t s f else {
            f.kind = Named
            f.child = n.b
          }
        }
        parse.Constructor => {
          let arg = s.nodes[int n.a]
          if lex.same word "cap" then {
            let name = spelling s arg
            if arg.kind == parse.Constructor && lex.same name "prog" then {
              f.kind = Program
              f.child = arg.a
            } else if arg.kind == parse.Primitive && lex.same name "prog0" then {
              let elem = intern t Unit 0 0
              result = intern t Program elem 0
            } else {
              let code = capability name
              if arg.kind != parse.NamedType || code == 0 then fail t "unknown capability kind" else result = intern t Cap code 0
            }
          } else {
            f.kind = constructor word
            if f.kind == Invalid && !lex.same word "point" then fail t "unknown type constructor"
            f.child = n.a
          }
        }
        parse.Fixed => {
          f.kind = if lex.same word "arr" then Fixed else Bound
          f.size = u32 (literal t s n.a 0xffffffff)
          if f.size == 0 then fail t "expected a positive count"
          f.child = n.b
        }
        _ => fail t "expected a transferable type"
      }
      if f.child != 0 then {
        if depth == frames.len then {
          fail t "type too deep"
          return 0
        }
        frames[depth] = f
        depth = depth + 1
        id = f.child
        continue
      }
    }
    if depth == 0 then return result
    depth = depth - 1
    var f = frames[depth]
    if f.kind == Named then {
      if f.count == f.args.len then {
        fail t "more than 8 type arguments"
        return 0
      }
      f.args[f.count] = result
      f.count = f.count + 1
      f.child = s.nodes[int f.child].next
      if f.child != 0 then {
        frames[depth] = f
        depth = depth + 1
        id = f.child
      } else result = named t s f
    } else if f.kind == Packed then {
      let elem = t.items[int result]
      if elem.kind != Named then {
        fail t "packed needs an enum"
        return 0
      }
      let body = s.nodes[int s.nodes[int elem.a].a]
      if body.kind != parse.Enumeration then {
        fail t "packed needs an enum"
        return 0
      }
      var v = body.a
      while v != 0 && s.nodes[int v].a == 0 { v = s.nodes[int v].next }
      if body.b == 0 || v != 0 then result = intern t Packed result 0
    } else if f.kind != Invalid then result = intern t f.kind result f.size
  }
  0
}

fn fields t ref Table, s ref Source, values ref buffer u32, head u32, bindings u32 = {
  var id = head
  while id != 0 && t.error.len == 0 {
    let p = s.nodes[int id]
    let ty = read t s p.a bindings
    if values.len == 524288 then {
      fail t "too many field references"
      return
    }
    push values ty
    id = p.next
  }
}

fn expand t ref Table, s ref Source, values ref buffer u32 = {
  var i = 1
  while i < t.items.len && t.error.len == 0 {
    let x = t.items[i]
    if x.kind == Alias then {
      let value = read t s s.nodes[int x.a].a x.b
      t.items[i].first = value
    } else if x.kind == Named then {
      let body = s.nodes[int s.nodes[int x.a].a]
      let first = values.len
      if body.kind == parse.Record then fields t s values body.a x.b else {
        var v = body.a
        while v != 0 {
          fields t s values s.nodes[int v].a x.b
          v = s.nodes[int v].next
        }
      }
      t.items[i].first = u32 first
      t.items[i].count = u32 (values.len - first)
    }
    i = i + 1
  }
}

fn plain t ref Table, id u32 -> u32 = {
  var value = id
  for _ in 0..t.items.len {
    let x = t.items[int value]
    if x.kind != Alias then return value
    value = x.first
  }
  fail t "type contains itself"
  0
}

fn argument t ref Table, s ref Source, root u32 -> u32 = {
  let d = s.nodes[int root]
  if d.kind != parse.Function || d.b != 0 || d.c == 0 || s.nodes[int d.a].next != 0 then {
    fail t "a program needs a body, no result and at most one transferable argument"
    return 0
  }
  if d.a == 0 then return intern t Unit 0 0
  read t s s.nodes[int d.a].a 0
}
