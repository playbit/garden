-- The type bytes are the checked hash encoding. The kinds after Program are
-- internal. Named types retain the declaration and argument list.
type Kind = enum#byte Invalid#0 | Unit#1 | Never#2 | Int#3 | Byte#4 | Float#5 | Bool#6 | I8#7 | I16#8 | I32#9 | U16#10 | U32#11 | U64#12 | F32#13 | Cell#14 | Named#15 | Fixed#16 | Array#17 | Bound#18 | Buffer#19 | View#20 | Ref#21 | Link#22 | Optional#23 | Packed#24 | Send#25 | Receive#26 | Task#27 | Cap#28 | Function#29 | Tuple#30 | Range#31 | Variable#32 | Prog#33 | Slice#34 | Object#35 | Opened#36 | Program#37 | Alias#38 | List#39 | Unbound#40 | IntOperand#41

type Source = rec
  input parse.Input,
  nodes view parse.Node,
  definitions slice snapshot.Definition,
  refs view u32,
  program slice u32

type Type = rec
  kind Kind,
  variable bool,
  zero_height byte,
  global_height byte,
  inst_depth byte,
  a u32,
  b u32,
  next u32,
  plain u32,
  first u32,
  count u32

-- A raw unit can continue at the next independent declaration.
-- Keep the type IDs and the current signature's type variable names
-- until the driver renders the diagnostics.
type Issue = rec
  function u32,
  code byte,
  member u32,
  statement u32,
  subject u32,
  expected u32,
  actual u32,
  variables buffer 8 u32,
  message buffer 128 byte

-- Owned object checks also cover fields queued by fold.require
-- before validation has interned the fields of a nominal type.
type Table = rec
  memory cap Memory,
  values view fold.Entry in memory,
  buckets arr 4096 u32,
  error buffer 128 byte,
  issues opt ref buffer Issue,
  output opt ref buffer byte,
  cycles opt ref buffer u32,
  waits opt ref buffer u32,
  code byte,
  subject u32,
  actual u32,
  expected u32,
  conflict bool,
  reads ref buffer u32,
  uses ref buffer instance.Use,
  parents ref buffer u32,
  projections ref buffer routes.Field,
  operands ref buffer instance.Operand,
  loans ref buffer instance.Loan,
  slots ref buffer instance.LocalSlot,
  concrete ref buffer placement.Concrete,
  layouts ref buffer placement.Value,
  read_cursor u32,
  operand u32,
  written bool,
  recording_body bool,
  block u32,
  check_only bool,
  scope u32,
  in_declaration bool,
  first_type u32,
  excess_store bool,
  store_limit u32,
  function u32,
  member u32,
  statement u32,
  variables buffer 8 u32,
  pattern bool,
  objects bool,
  letters arr 26 u32,
  in_body bool,
  pending ref buffer u32,
  stores ref buffer instance.Store,
  checked int,
  refused_holder bool,
  invalid_schema u16,
  items buffer Type

fn fail t ref Table, message str = {
  if t.error.len == 0 then { for c in message { push t.error c } }
}

-- Only diagnostics with a known source site carry a code.
fn reject t ref Table, code byte, message str = {
  if t.error.len != 0 then return
  t.code = code
  fail t message
}

fn recovering t ref Table -> bool = if let _ = t.issues then true else false

-- A typed operation may fail before it has selected a more specific
-- code. Recovery belongs at a declaration or statement boundary.
fn collect_type t ref Table -> bool = {
  if t.error.len != 0 && t.code == 0 && recovering t then t.code = 8
  collect t
}

fn collect t ref Table -> bool = {
  if t.error.len == 0 || t.code == 0 then return false
  if let issues = t.issues then {
    if issues.len >= 1024 then return false
    push issues Issue { t.function, t.code, t.member, t.statement, t.subject, t.expected, t.actual, t.variables, t.error }
    t.error = buffer 128 byte
    t.code = 0
    t.expected = 0
    t.actual = 0
    t.subject = 0
    return true
  }
  false
}

-- lang/run.c stops after the first pass that reports anything: names
-- and types, then what suspends, then storage and references. The body
-- walk reports for all three. A limit and a type that contains itself are reported beside any.
fn stage item Issue -> int = {
  let message = item.message[0..item.message.len]
  match item.code {
    4 => 0
    13 => if lex.same message "unbound temporary handle" || lex.same message "unmatched handle" then 3 else 1
    20 => if lex.same message "global initializer suspends" then 2 else 1
    25 => if lex.same message "type contains itself" then 0 else 3
    21 | 22 | 23 | 24 | 26 | 27 | 29 | 33 => 3
    _ => 1
  }
}

fn detail t ref Table, code byte, message str, subject u32, expected u32, actual u32 = {
  if t.error.len != 0 then return
  t.subject = subject
  t.expected = expected
  t.actual = actual
  reject t code message
}

fn mismatch t ref Table, message str, expected u32, actual u32 = {
  if t.error.len != 0 then return
  t.expected = expected
  t.actual = actual
  reject t 8 message
}

const NO_MEMBER u32 = 0xffffffff

fn diagnostic t ref Table, s ref Source -> buffer byte = {
  var out = buffer byte
  if t.code != 0 then {
    parse.put out "E0"
    if t.code < 10 then push out 48
    parse.decimal out (int t.code)
    push out 32
    if t.member == NO_MEMBER then push out 63 else {
      let d = s.definitions[int t.member]
      parse.put out s.input.source[d.name..d.end]
    }
    push out 58
    parse.decimal out (int t.statement)
    push out 32
  }
  parse.put out t.error[0..t.error.len]
  out
}

-- A child can intern a type before its parent uses it. Retain
-- the use even on a cache hit. A declaration records its
-- original type once, before walking through aliases.
fn concrete t ref Table, id u32 = {
  if !t.recording_body || t.in_declaration || t.items[int id].variable then return
  if t.concrete.len > int t.first_type then {
    let last = t.concrete[t.concrete.len - 1]
    if u32 last.id == id && last.before == t.read_cursor && u32 last.member == t.member && last.statement == t.statement then return
  }
  push t.concrete placement.Concrete { u16 id, u16 t.member, t.statement, t.read_cursor }
}

fn intern t ref Table, kind Kind, a u32, b u32 -> u32 = {
  if kind == Invalid || t.error.len != 0 then return 0
  let slot = (int a * 4051 + int b * 67211 + int (byte kind) * 1399) % 4096
  var id = t.buckets[slot]
  while id != 0 {
    let x = t.items[int id]
    if x.kind == kind && x.a == a && x.b == b then {
      if kind == Named || kind == Alias then concrete t id
      return id
    }
    id = x.next
  }
  if t.items.len == 65536 then {
    fail t "more than 65536 types"
    return 0
  }
  if kind == Object then t.objects = true
  id = u32 t.items.len
  var generic = kind == Variable
  if kind == Named || kind == Alias then generic = t.items[int b].variable else if kind != Cap && kind != Variable then {
    generic = t.items[int a].variable
    if kind == List || kind == Function then generic = generic || t.items[int b].variable
  }
  push t.items Type { kind = kind, variable = generic, a = a, b = b, next = t.buckets[slot] }
  t.buckets[slot] = id
  if kind == Named || kind == Alias then concrete t id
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

-- A stored absolute name can parse as a field chain. Resolution
-- marks the token that ends its namespace-qualified reference.
fn operand s ref Source, id u32 -> parse.Node = {
  var n = s.nodes[int id]
  if n.kind == parse.Field && s.refs[int n.token] != 0 then n.kind = parse.Name
  n
}

-- Tokens are allocated in member order, even when namespaces are
-- parsed in a different order. A variant belongs to its enum's member.
fn member definitions slice snapshot.Definition, token u32 -> int = {
  var lo = 0
  var hi = definitions.len
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    if definitions[mid].token <= int token then lo = mid else hi = mid
  }
  lo
}

fn spelling s ref Source, n parse.Node -> str = parse.spelling s.input (int n.token)

type Frame = rec
  node u32,
  child u32,
  args arr 32 u32,
  results bool,
  count int,
  kind Kind,
  size u32

fn count t ref Table, head u32 -> u32 = {
  var list = head
  var n = u32 0
  while list != 0 {
    n = n + 1
    list = t.items[int list].b
  }
  n
}

fn list_of t ref Table, args slice u32 -> u32 = {
  var n = args.len
  var list = u32 0
  while n > 0 {
    n = n - 1
    list = intern t List args[n] list
  }
  list
}

-- Reading an alias can name a record whose fields are still
-- deferred. A signature needs only its name and type arguments.
type Reads = enum#byte Reuse#0 | Written#1 | AliasBody#2

fn named t ref Table, s ref Source, frame ref Frame, reads Reads -> u32 = {
  let n = s.nodes[int frame.node]
  let target = s.refs[int n.token]
  if target == 0 || target >= 0x80000000 then {
    detail t 5 "unbound type" n.token 0 0
    return 0
  }
  let index = member s.definitions (target - 1)
  let def = s.definitions[index].node
  let decl = s.nodes[int def]
  if decl.kind != parse.Type || decl.token != target - 1 then {
    detail t 5 "unknown type operand" n.token 0 0
    if s.nodes[int frame.node].kind != parse.Name then {
      t.member = u32 (member s.definitions n.token)
      t.statement = 0
    }
    return 0
  }
  var arity = 0
  var arg = decl.b
  while arg != 0 {
    arity = arity + 1
    arg = s.nodes[int arg].next
  }
  let body = s.nodes[int decl.a]
  let nominal = body.kind == parse.Record || body.kind == parse.Enumeration
  if reads != Reuse && !(reads == AliasBody && nominal) && (arity != 0 || frame.count == 0) then instance.read_index t index
  if arity != frame.count then {
    fail t "wrong number of type arguments"
    t.subject = n.token
    t.expected = u32 arity
    t.actual = u32 frame.count
    type_error t s frame.node 9
    return 0
  }
  let list = list_of t frame.args[0..arity]
  if !nominal && t.values[index].state != fold.VISITED then fold.require t s def 0
  intern t (if nominal then Named else Alias) def list
}

-- In an expression, arr 3 (Pair int byte) is a call. Read the
-- same types as in a declaration, keeping the expression nodes
-- for the caller. A generic argument occupies exactly one atom.
fn word_node t ref Table, s ref Source, frame ref Frame, argument bool, root bool, end u32 -> parse.Node = {
  let atom = s.nodes[int frame.node]
  let call = atom.kind == parse.Call
  if call then frame.node = atom.a
  var n = s.nodes[int frame.node]
  let word = spelling s n
  if n.kind != parse.Name || word.len == 0 then {
    fail t "expected a type"
    return n
  }
  if !argument && !root && !call && lex.lower word[0] && !parse.primitive word && !parse.constructor word && atom.next != 0 then {
    let next = s.nodes[int atom.next]
    let index = fold.declaration s next
    if index >= 0 && s.nodes[int s.definitions[index].node].kind == parse.Constant then detail t 5 "unknown type operand" n.token 0 0 else detail t 10 "invalid count" n.token 0 0
    return n
  }
  if !argument && !root && atom.next != 0 && atom.next != end && (call || !parse.constructor word) then fail t "extra type operand"
  if lex.upper word[0] then {
    n.kind = parse.NamedType
    n.b = if call then atom.b else u32 0
    return n
  }
  if s.refs[int n.token] != 0 || n.a != 0 then fail t "expected a type word"
  if parse.primitive word && !call then {
    n.kind = parse.Primitive
    return n
  }
  if !parse.constructor word || argument && !call || call && !argument && !root then {
    if argument && !call && parse.constructor word then detail t 8 "type argument needs parentheses" n.token 0 0 else reject t 8 "expected a type constructor"
    return n
  }
  n.kind = parse.Constructor
  n.a = if call then atom.b else atom.next
  if n.a == 0 then fail t "missing element type"
  if lex.same word "arr" || lex.same word "buffer" then {
    let operand = s.nodes[int n.a]
    let i = fold.declaration s operand
    if operand.kind == parse.Integer || operand.kind == parse.Name && i >= 0 && s.nodes[int s.definitions[i].node].kind == parse.Constant then {
      n.kind = parse.Fixed
      n.b = operand.next
      if n.b == 0 then fail t "missing element type"
    }
  }
  n
}

-- Each pending syntax node waits for its element or type arguments.
-- Record and enum fields are expanded later, once per concrete type,
-- so a channel carrying its enclosing record closes a graph edge.
-- Packing only changes an enum that has payloads or implicit tags.
fn read t ref Table, s ref Source, start u32, bindings u32 -> u32 = read_until t s start bindings 0 (if t.pattern then Written else Reuse)

-- Written types belong to a declaration. A type read from
-- expression words keeps the enclosing statement. A failing
-- constant may already have supplied its own diagnostic site.
fn count_error t ref Table, s ref Source, id u32 = {
  if !recovering t then {
    if t.code == 0 then t.code = 10
    return
  }
  let n = s.nodes[int id]
  let owner = fold.declaration s n
  var generic = false
  if owner >= 0 then {
    let decl = s.nodes[int s.definitions[owner].node]
    generic = decl.kind == parse.Type && decl.b != 0
  }
  t.error = buffer 128 byte
  detail t 10 (if generic then "generic count" else if n.kind == parse.Integer && n.a != 0 then "unit in count" else "invalid count") n.token 0 0
}

fn type_error t ref Table, s ref Source, id u32, code byte = {
  if t.error.len == 0 || t.code != 0 then return
  let n = s.nodes[int id]
  if n.kind == parse.Fixed || n.kind == parse.Constructor || n.kind == parse.NamedType then {
    t.member = u32 (member s.definitions n.token)
    t.statement = 0
  }
  t.code = code
}

-- Reads belong to the written signature, value or operand.
-- Looking up a field of a specialization does not reread its count.
-- Resolve a named operand before reading its siblings.
-- A record or enum ends this walk. Its fields stay lazy.
fn read_until t ref Table, s ref Source, start u32, bindings u32, end u32, reads Reads -> u32 = {
  var frames = buffer Frame
  var aliases = 0
  var base = 0
  var depth = 0
  var id = start
  var result = u32 0
  while t.error.len == 0 {
    if id != 0 then {
      var f = Frame { node = id }
      var n = s.nodes[int id]
      if n.kind == parse.Name || n.kind == parse.Call then {
        n = word_node t s f (depth != 0 && frames[depth - 1].kind == Named) (depth == 0) end
        if t.error.len != 0 then return 0
      }
      let word = spelling s n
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
          if slot == 0 && n.b == 0 && word.len == 1 && lex.upper word[0] then {
            if t.pattern && aliases == 0 then result = variable t s n.token else if s.nodes[int f.node].kind == parse.Name || t.in_body && aliases == 0 && bindings == 0 then {
              result = t.letters[int word[0] - 65]
              if result == 0 then detail t 5 "unbound type letter" n.token 0 0
            } else detail t 5 "unbound type letter" n.token 0 0
          } else if slot >= 0x80000000 then {
            var list = bindings
            var i = slot & 0x7fffffff
            while i > 1 && list != 0 {
              i = i - 1
              list = t.items[int list].b
            }
            if list == 0 || n.b != 0 then fail t "unbound type parameter" else {
              result = t.items[int list].a
              if t.items[int result].kind == Unbound then fail t "unbound type argument"
            }
          } else if n.b == 0 then {
            result = named t s f (if aliases == 0 then reads else Reuse)
            let x = t.items[int result]
            if x.kind == Alias && x.first == 0 then {
              var parent = base
              while parent != 0 {
                let alias = frames[parent - 1]
                if alias.size == result then {
                  t.member = u32 (member s.definitions (slot - 1))
                  t.statement = 0
                  detail t 25 "type contains itself" 0 0 result
                  return 0
                }
                parent = alias.count
              }
              if aliases == 64 then {
                fail t "definitions nest deeper than 64"
                return 0
              }
              f.kind = Alias
              f.count = base
              base = depth + 1
              f.size = result
              f.child = s.nodes[int x.a].a
              aliases = aliases + 1
            }
          } else {
            f.kind = Named
            f.child = n.b
          }
        }
        parse.Constructor => {
          var arg = s.nodes[int n.a]
          if lex.same word "cap" then {
            let name = spelling s arg
            if arg.kind == parse.Name then {
              if arg.a != 0 || !lex.same name "prog" && arg.next != 0 && arg.next != end then fail t "invalid capability operand"
              arg.kind = parse.NamedType
              if lex.same name "prog" then {
                arg.kind = parse.Constructor
                arg.a = arg.next
                if arg.a == 0 then fail t "missing program argument type"
              } else if lex.same name "prog0" then arg.kind = parse.Primitive
            }
            if arg.kind == parse.Constructor && lex.same name "prog" then {
              f.kind = Program
              f.child = arg.a
            } else if arg.kind == parse.Primitive && lex.same name "prog0" then {
              let elem = intern t Unit 0 0
              result = intern t Program elem 0
            } else {
              let code = capability name
              if arg.kind != parse.NamedType || code == 0 then {
                if t.error.len == 0 then t.subject = arg.token
                fail t "unknown capability kind"
                type_error t s f.node 5
              } else result = intern t Cap code 0
            }
          } else {
            f.kind = constructor word
            if f.kind == Invalid && !lex.same word "point" then fail t "unknown type constructor"
            f.child = n.a
          }
        }
        parse.FunctionType => {
          f.kind = Function
          f.results = n.a == 0
          f.child = if f.results then n.b else n.a
          if f.child == 0 then result = intern t Function 0 0
        }
        parse.Fixed => {
          f.kind = if lex.same word "arr" then Fixed else Bound
          if reads != Reuse && aliases == 0 && s.nodes[int n.a].kind == parse.Name then instance.read_data t s s.nodes[int n.a] true
          f.size = fold.count t s n.a (if t.pattern && aliases == 0 then 0 else 1)
          type_error t s f.node 10
          if t.error.len != 0 && t.code == 10 then count_error t s n.a
          f.child = n.b
        }
        _ => fail t "expected a transferable type"
      }
      if f.child != 0 then {
        if depth - base == 64 then {
          fail t "type too deep"
          return 0
        }
        if depth == frames.len then push frames f else frames[depth] = f
        depth = depth + 1
        id = f.child
        continue
      }
    }
    if t.error.len != 0 then return 0
    if depth == 0 then return result
    depth = depth - 1
    var f = frames[depth]
    if f.kind == Named || f.kind == Function then {
      if f.kind == Named && f.count == 8 then {
        fail t "more than 8 type arguments"
        return 0
      }
      if f.count == f.args.len then {
        fail t "more than 32 function parameters or results"
        return 0
      }
      f.args[f.count] = result
      f.count = f.count + 1
      f.child = s.nodes[int f.child].next
      if f.child == 0 then {
        if f.kind == Named then result = named t s f (if aliases == 0 then reads else Reuse) else if f.results then {
          let outputs = list_of t f.args[0..f.count]
          result = intern t Function f.size outputs
        } else {
          f.size = list_of t f.args[0..f.count]
          f.results = true
          f.count = 0
          f.child = s.nodes[int f.node].b
          if f.child == 0 then result = intern t Function f.size 0
        }
      }
      if f.child != 0 then {
        frames[depth] = f
        depth = depth + 1
        id = f.child
      }
    } else if f.kind == Alias then {
      t.items[int f.size].first = result
      result = f.size
      aliases = aliases - 1
      base = f.count
    } else if f.kind == Packed then {
      result = packed_type t s result
      if result == 0 && t.subject == 0 then t.subject = s.nodes[int f.node].token
      type_error t s f.node 8
    } else if f.kind != Invalid then result = intern t f.kind result f.size
  }
  0
}

-- Field storage follows the syntax node budget, including concrete
-- type instances. The boot hash counts all fields as hash edges.
-- The root occupies slot zero and is not an edge.
fn append_field t ref Table, values ref buffer u32, limit int, ty u32 = {
  if values.len > limit then fail t "too many field references" else push values ty
}

fn parameters t ref Table, s ref Source, decl parse.Node -> u32 = {
  var params = buffer 8 u32
  var arg = decl.b
  while arg != 0 {
    let ty = intern t Variable (u32 params.len) 0
    push params ty
    arg = s.nodes[int arg].next
  }
  list_of t params[0..params.len]
}

-- Validate the declaration pattern even for omitted fields and
-- variants never selected by a constructor.
fn check_field t ref Table, s ref Source, head u32, bindings u32, record bool, id u32, reads Reads = {
  let f = s.nodes[int id]
  let name = spelling s f
  let ty = read_until t s f.a bindings 0 reads
  if t.items[int ty].plain == 0 then normalize_range t s (int ty) (int ty + 1)
  if t.error.len != 0 then return
  var owner = u32 0
  var duplicate = false
  let root = if f.b != 0 then parse.spelling s.input (int f.b) else ""
  var other = head
  while other != id {
    let field = s.nodes[int other]
    if lex.same (spelling s field) name then duplicate = true
    if f.b != 0 && lex.same (spelling s field) root then owner = other
    other = field.next
  }
  if f.b != 0 then {
    if !record || t.items[int t.items[int ty].plain].kind != View || owner == 0 then {
      detail t 8 "in needs a view rooted in an earlier Memory field" id (if record then 1 else 0) ty
      return
    }
    let handle = read t s s.nodes[int owner].a bindings
    if t.items[int handle].plain == 0 then normalize_range t s (int handle) (int handle + 1)
    let cap_type = t.items[int t.items[int handle].plain]
    if cap_type.kind != Cap || cap_type.a != capability "Memory" then {
      detail t 8 "in needs a view rooted in an earlier Memory field" id (if record then 1 else 0) ty
      return
    }
  }
  if duplicate then reject t 6 "duplicate field name"
}

fn check_variant t ref Table, s ref Source, body parse.Node, id u32 = {
  let tag_node = s.nodes[int id].b
  var current = u64 0
  if tag_node != 0 then {
    let tag, _ = parse.unsigned (spelling s s.nodes[int tag_node]) 0xffffffffffffffff
    current = tag
  }
  var v = body.a
  var variants = 0
  var duplicate = false
  while v != id {
    variants = variants + 1
    if variants == 256 then {
      reject t 4 "more than 256 variants"
      return
    }
    if body.b != 0 then {
      let prior, _ = parse.unsigned (spelling s s.nodes[int s.nodes[int v].b]) 0xffffffffffffffff
      if prior == current then duplicate = true
    }
    v = s.nodes[int v].next
  }
  if duplicate then detail t 8 "duplicate enum tag" s.nodes[int tag_node].token 0 0
}

-- Check the pattern once at first demand. Only the reads before
-- the first failure can take precedence over its diagnostic.
fn demand t ref Table, s ref Source, index u32 = {
  let node = s.definitions[int index].node
  let decl = s.nodes[int node]
  let body = s.nodes[int decl.a]
  let record = body.kind == parse.Record
  t.member = index
  t.statement = 0
  if !record && body.kind != parse.Enumeration then {
    let _ = read_until t s decl.a 0 0 AliasBody
    return
  }
  let bindings = parameters t s decl
  var head = body.a
  while head != 0 && t.error.len == 0 {
    var first = head
    if !record then {
      check_variant t s body head
      first = s.nodes[int head].a
    }
    var id = first
    while id != 0 && t.error.len == 0 {
      check_field t s first bindings record id Written
      id = s.nodes[int id].next
    }
    if record then return
    head = s.nodes[int head].next
  }
}

-- A completed type has already checked its pattern at first use.
fn validate_node t ref Table, s ref Source, id u32 = {
  let node = s.nodes[int id]
  let i = member s.definitions node.token
  if t.values[i].mark == 2 then return
  t.member = u32 i
  t.statement = 0
  let decl = s.nodes[int s.definitions[i].node]
  let body = s.nodes[int decl.a]
  if node.kind == parse.Fixed then {
    let _ = fold.count t s node.a 0
    if t.error.len != 0 && t.code != 4 then count_error t s node.a
    return
  }
  if node.kind == parse.Variant then {
    check_variant t s body id
    return
  }
  var head = body.a
  if body.kind == parse.Enumeration then {
    var next = s.nodes[int head].next
    while next != 0 && s.nodes[int next].token < node.token {
      head = next
      next = s.nodes[int head].next
    }
    head = s.nodes[int head].a
  }
  check_field t s head (parameters t s decl) (body.kind == parse.Record) id Reuse
}

-- Signature-only queries and declarations never instantiated still
-- check every field. Reading a field can append work.
fn validate t ref Table, s ref Source = {
  while t.checked < t.pending.len && t.error.len == 0 {
    let id = t.pending[t.checked]
    t.checked = t.checked + 1
    validate_node t s id
    let _ = collect_type t
  }
}

fn fields t ref Table, s ref Source, values ref buffer u32, limit int, head u32, bindings u32 = {
  var id = head
  while id != 0 && t.error.len == 0 {
    let p = s.nodes[int id]
    let ty = read t s p.a bindings
    append_field t values limit ty
    id = p.next
  }
}

fn nominal_fields t ref Table, s ref Source, values ref buffer u32, limit int, body parse.Node, bindings u32 = {
  if body.kind == parse.Record then fields t s values limit body.a bindings else {
    var v = body.a
    while v != 0 && t.error.len == 0 {
      fields t s values limit s.nodes[int v].a bindings
      v = s.nodes[int v].next
    }
  }
}

fn signature t ref Table, values ref buffer u32, limit int, head u32 = {
  var list = head
  while list != 0 && t.error.len == 0 {
    let x = t.items[int list]
    append_field t values limit x.a
    list = x.b
  }
}

-- A type argument participates in nominal identity, but only its use
-- in a field contributes to the boot graph. Use the edges themselves
-- as a queue. A nonzero first offset marks an expanded type.
-- Slot zero is the next root. Reuse previously expanded fields
-- without walking earlier roots again.
fn expand t ref Table, s ref Source, values ref buffer u32, root u32 = {
  if t.error.len != 0 then return
  if values.len == 0 then push values 0
  values[0] = t.items[int root].plain
  let limit = 524288
  let fresh = values.len
  var cursor = 0
  while cursor < values.len && t.error.len == 0 {
    let id = int values[cursor]
    cursor = if cursor == 0 then fresh else cursor + 1
    let x = t.items[id]
    if x.first != 0 then continue
    let first = values.len
    match x.kind {
      Named => {
        let index = member s.definitions s.nodes[int x.a].token
        if t.values[index].state != fold.VISITED then fold.require t s x.a 0
        let before = t.items.len
        let body = s.nodes[int s.nodes[int x.a].a]
        nominal_fields t s values limit body x.b
        normalize t s before
        if x.b != 0 && !x.variable then {
          for j in before..t.items.len {
            if t.items[j].kind != Named || t.items[j].b == 0 then continue
            if x.inst_depth >= 31 then {
              detail t 4 "generic instance depth" s.nodes[int x.a].token 0 0
              return
            }
            t.items[j].inst_depth = x.inst_depth + 1
          }
        }
        if t.error.len != 0 then return
        for j in first..values.len { values[j] = t.items[int values[j]].plain }
      }
      Tuple => signature t values limit x.a
      Function => {
        signature t values limit x.a
        signature t values limit x.b
      }
      Cap | Variable => { }
      _ => { if x.a != 0 then append_field t values limit x.a }
    }
    t.items[id].first = u32 first
    t.items[id].count = u32 (values.len - first)
  }
}

-- Validate the representation. If packing has no effect, preserve
-- the original name for invariant positions such as array elements.
fn packed_type t ref Table, s ref Source, id u32 -> u32 = {
  var elem = t.items[int id]
  while elem.kind == Alias { elem = t.items[int elem.first] }
  if elem.kind == Named then {
    let body = s.nodes[int s.nodes[int elem.a].a]
    if body.kind == parse.Enumeration then {
      var v = body.a
      while v != 0 && s.nodes[int v].a == 0 { v = s.nodes[int v].next }
      if body.b != 0 && v == 0 then return id
      return intern t Packed id 0
    }
  }
  if t.error.len == 0 then t.actual = id
  fail t "packed needs an enum"
  0
}

-- Normalize through constructors and type arguments before following
-- field edges. A nominal declaration ends the search, so a recursive
-- field can refer back to the same instance through an alias.
-- A wrapper can be the first type requested even when its
-- alias operand was interned before the start of this walk.
fn normalize t ref Table, s ref Source, start int = normalize_range t s start t.items.len

-- A single field can precede a failed alias in a later parameter.
-- Visit its dependencies without retrying that unrelated alias.
fn normalize_range t ref Table, s ref Source, start int, end int = {
  var stack = buffer u32
  for root in start..end {
    if t.error.len != 0 then return
    if t.items[root].plain != 0 then continue
    var id = u32 root
    var depth = 0
    loop {
      var x = t.items[int id]
      if x.kind == Alias && x.first == 0 then {
        x.first = read t s s.nodes[int x.a].a x.b
        if t.error.len != 0 then return
        t.items[int id].first = x.first
      }
      t.items[int id].plain = 0xffffffff
      let left = if x.kind == Alias then x.first else if x.kind == Named || x.kind == Cap || x.kind == Variable then u32 0 else x.a
      let right = if x.kind == Named || x.kind == List || x.kind == Function then x.b else u32 0
      let a = t.items[int left].plain
      let b = t.items[int right].plain
      if a == 0xffffffff || b == 0xffffffff then {
        fail t "type contains itself"
        return
      }
      if left != 0 && a == 0 || right != 0 && b == 0 then {
        if depth == stack.len then push stack id else stack[depth] = id
        depth = depth + 1
        id = if left != 0 && a == 0 then left else right
        continue
      }
      var plain = id
      if x.kind == Alias then plain = a else if a != left || b != right then {
        plain = intern t x.kind (if left == 0 then x.a else a) (if right == 0 then x.b else b)
      }
      if t.error.len != 0 then return
      t.items[int plain].plain = plain
      t.items[int id].plain = plain
      if depth == 0 then break
      depth = depth - 1
      id = stack[depth]
    }
  }
}

fn entry s ref Source, d parse.Node -> bool = d.kind == parse.Function && d.b == 0 && d.c != 0 && s.nodes[int d.a].next == 0 && (d.a == 0 || s.nodes[int d.a].a != 0)

fn argument t ref Table, s ref Source, root u32 -> u32 = {
  let d = s.nodes[int root]
  if !entry s d then {
    fail t "a program needs a body, no result and at most one transferable argument"
    return 0
  }
  if d.a == 0 then return intern t Unit 0 0
  let ty = s.nodes[int d.a].a
  read_until t s ty 0 0 Written
}

-- Variables are numbered by their first occurrence in the signature.
-- Untyped parameters introduce a variable named for that parameter.
fn variable t ref Table, s ref Source, token u32 -> u32 = {
  let word = parse.spelling s.input (int token)
  for i in 0..t.variables.len {
    if lex.same word (parse.spelling s.input (int t.variables[i])) then return intern t Variable (u32 i) 0
  }
  if t.variables.len == 8 then {
    fail t "more than 8 type variables"
    return 0
  }
  let index = u32 t.variables.len
  push t.variables token
  intern t Variable index 0
}

fn pattern_type t ref Table, s ref Source, decl parse.Node -> u32 = {
  trim t.variables
  var inputs = buffer 32 u32
  var outputs = buffer 32 u32
  var id = decl.a
  while id != 0 && t.error.len == 0 {
    if inputs.len == 32 then {
      fail t "more than 32 parameters"
      return 0
    }
    let param = s.nodes[int id]
    let name = spelling s param
    var prev = decl.a
    while prev != id {
      let other = s.nodes[int prev]
      if lex.same name (spelling s other) then {
        fail t "duplicate parameter"
        return 0
      }
      prev = other.next
    }
    let ty = if param.a == 0 then variable t s param.token else read t s param.a 0
    push inputs ty
    id = param.next
  }
  id = decl.b
  while id != 0 && t.error.len == 0 {
    if outputs.len == 32 then {
      fail t "more than 32 results"
      return 0
    }
    let ty = read t s id 0
    push outputs ty
    id = s.nodes[int id].next
  }
  let params = list_of t inputs[0..inputs.len]
  let results = list_of t outputs[0..outputs.len]
  intern t Function params results
}

fn declared_at t ref Table, id u32, index int = {
  t.in_declaration = false
  if t.recording_body && t.error.len == 0 then push t.concrete placement.Concrete { u16 id, u16 index, 0, t.read_cursor }
}

fn declared t ref Table, s ref Source, decl parse.Node -> u32 = {
  let start = t.items.len
  t.in_declaration = true
  t.pattern = true
  let sig = pattern_type t s decl
  t.pattern = false
  normalize t s start
  declared_at t sig (member s.definitions decl.token)
  sig
}

fn function t ref Table, s ref Source, decl parse.Node -> u32 = {
  let sig = declared t s decl
  if t.error.len != 0 then return 0
  t.items[int sig].plain
}
