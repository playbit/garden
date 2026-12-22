-- The code hash format in lang/hash.c. The preimage has no traversal
-- IDs. A call leaves a reference to the selected concrete instance.
-- The type table can grow as we visit fields. Reserve one slot per
-- possible type ID for boot, then one for its code encoding. The
-- function and data counts are known before we allocate the graph.
const NAMED u32 = 65536

const FUNCTIONS u32 = 131072

type Requirement = rec member u32, binary bool, digest arr 32 byte

fn token g ref hash.Graph, text str = {
  hash.word g (u32 text.len)
  for c in text { hash.put g c }
}

-- A function result list starts with its count, even when empty.
type Tail = rec head u32, counted bool

-- Unlike the structural boot graph, code writes types inline and
-- erases the argument of a program identity or capability.
-- A generic argument may itself be the results of another call.
fn put_type g ref hash.Graph, t ref types.Table, start u32 = {
  var stack = buffer Tail
  var depth = 0
  var id = t.items[int start].plain
  while t.error.len == 0 && !g.overflow {
    if id == 0 then {
      if depth == 0 then return
      depth = depth - 1
      let tail = stack[depth]
      id = tail.head
      if tail.counted then hash.word g (types.count t id)
      if id == 0 then continue
    }
    let x = t.items[int id]
    if x.kind == types.List then {
      if x.b != 0 then depth = instance.save stack depth Tail { x.b, false }
      id = x.a
      continue
    }
    hash.put g (byte x.kind)
    id = x.a
    match x.kind {
      types.Fixed | types.Bound => hash.wide g (u64 x.b)
      types.Prog | types.Program => id = 0
      types.Cap => {
        hash.put g (byte x.a)
        id = 0
      }
      types.Tuple => hash.word g (types.count t x.a)
      types.Named => {
        hash.edge g (NAMED + x.plain)
        id = 0
      }
      types.Function => {
        hash.word g (types.count t x.a)
        depth = instance.save stack depth Tail { x.b, true }
      }
      types.Variable | types.Invalid => types.fail t "unsupported type in code hash"
      _ => { }
    }
  }
}

fn signature g ref hash.Graph, t ref types.Table, head u32 = {
  hash.word g (types.count t head)
  var list = head
  while list != 0 {
    put_type g t t.items[int list].a
    list = t.items[int list].b
  }
}

-- A construction, bare variant and pattern all refer to the
-- concrete enum followed by the position of its variant.
fn constructor g ref hash.Graph, t ref types.Table, tree ref types.Source, n parse.Node, value u32 = {
  let ty = t.items[int value]
  if ty.kind != types.Named || ty.plain != value then {
    types.fail t "unchecked constructor in code hash"
    return
  }
  let body = tree.nodes[int tree.nodes[int ty.a].a]
  if n.kind == parse.Construct then {
    hash.put g 18
    hash.put g (if body.kind == parse.Enumeration then 1 else 0)
  }
  hash.edge g (NAMED + value)
  if body.kind == parse.Record then return
  var id = body.a
  var index = u32 0
  while id != 0 {
    let item = tree.nodes[int id]
    if item.token + 1 == tree.refs[int n.token] then {
      hash.word g index
      return
    }
    id = item.next
    index = index + 1
  }
  types.fail t "unknown variant in code hash"
}

fn word g ref hash.Graph, name str = {
  hash.put g 9
  token g name
}

-- A named alias in an operand list expands to the words of its
-- structure, including counts as integer literals. The list length
-- precedes the words. Walk the same structure to count and emit them.
fn words g ref hash.Graph, t ref types.Table, start u32, emit bool -> u32 = {
  var pending = buffer u32
  var depth = 0
  var id = start
  var count = u32 0
  while t.error.len == 0 && !g.overflow {
    if count > u32 hash.MAX_BYTES then {
      g.overflow = true
      break
    }
    if id == 0 then {
      if depth == 0 then break
      depth = depth - 1
      id = pending[depth]
      if id == 0 then {
        if emit then word g "->"
        count = count + 1
        continue
      }
    }
    let x = t.items[int id]
    id = x.a
    if x.kind == types.List then {
      if x.b != 0 then depth = instance.save pending depth x.b
      continue
    }
    count = count + 1
    match x.kind {
      types.Named => {
        if emit then {
          hash.put g 6
          hash.edge g (NAMED + x.plain)
        }
        id = 0
      }
      types.Function => {
        if emit then word g "fn"
        if x.b != 0 then depth = instance.save pending depth x.b
        depth = instance.save pending depth 0
      }
      types.Cap => {
        if emit then {
          word g "cap"
          word g (describe.capability x.a)
        }
        count = count + 1
        id = 0
      }
      types.Program | types.Prog => {
        if x.kind == types.Program then {
          if emit then word g "cap"
          count = count + 1
        }
        if t.items[int id].kind == types.Unit then id = 0
        if emit then word g (if id == 0 then "prog0" else "prog")
      }
      types.Invalid | types.Unit | types.Never | types.Range | types.Tuple | types.Variable | types.Unbound | types.IntOperand | types.Alias => types.fail t "unsupported type word in code hash"
      _ => {
        if emit then {
          let text = describe.word x.kind
          word g (if text[text.len - 1] == 32 then text[0..text.len - 1] else text)
        }
        if x.kind == types.Fixed || x.kind == types.Bound then {
          if emit then {
            hash.put g 2
            hash.wide g (u64 x.b)
          }
          count = count + 1
        }
      }
    }
  }
  count
}

fn list_length g ref hash.Graph, t ref types.Table, tree ref types.Source, calls slice u32, start u32 -> u32 = {
  var count = u32 0
  var id = start
  while id != 0 && !g.overflow && t.error.len == 0 {
    let slot = calls[int id]
    if slot >= instance.TYPE_WORD && slot != instance.LENGTH then {
      count = count + words g t (slot - instance.TYPE_WORD) false
      if count > u32 hash.MAX_BYTES then g.overflow = true
    } else count = count + 1
    id = tree.nodes[int id].next
  }
  count
}

type Visit = enum#byte Single#0 | Siblings#1 | Printers#2 | Arms#3 | Heads#4 | ArmValue#5 | Word#6 | Arguments#7 | StartEnd#8 | StartBoot#9 | From#10
type Step = rec id u32, visit Visit

-- A cell without an explicit word inherits the last component
-- of its entry function's namespace, even across a namespace move.
fn start_end g ref hash.Graph, tree ref types.Source, n parse.Node = {
  if n.b != 0 then {
    hash.word g (boot.count tree n.b)
    var name = n.b
    while name != 0 {
      token g (types.spelling tree tree.nodes[int name])
      name = tree.nodes[int name].next
    }
  }
  if n.flags == 3 then return
  let target = tree.nodes[int n.a]
  if target.kind == parse.Call && tree.nodes[int target.b].kind == parse.String then return
  let head = if target.kind == parse.Call then tree.nodes[int target.a] else target
  let d = tree.definitions[fold.declaration tree head]
  var end = d.end
  while end > d.name && tree.input.source[end - 1] != 46 { end = end - 1 }
  if end > d.name then end = end - 1
  var first = end
  while first > d.name && tree.input.source[first - 1] != 46 { first = first - 1 }
  token g tree.input.source[first..end]
}

-- open_boot and both typed starts include the structural
-- boot type even though ordinary Program types erase it.
fn expression g ref hash.Graph, t ref types.Table, tree ref types.Source, calls slice u32, printers slice u32, globals u32, body u32, owner u32, fields ref buffer u32 = {
  var work = buffer Step
  push work Step { body, Single }
  var top = 1
  while top != 0 && t.error.len == 0 && !g.overflow {
    top = top - 1
    let step = work[top]
    if step.visit == StartBoot then {
      types.expand t tree fields calls[int step.id]
      if t.error.len != 0 then return
      hash.edge g fields[0]
      let target = tree.nodes[int tree.nodes[int step.id].a]
      hash.word g (list_length g t tree calls target.b)
      if target.b != 0 then top = instance.save work top Step { target.b, Siblings }
      continue
    }
    if step.visit == StartEnd then {
      start_end g tree tree.nodes[int step.id]
      continue
    }
    if step.visit == From then {
      hash.put g (if step.id == 0 then 0 else 1)
      continue
    }
    if step.visit == Word then {
      hash.word g step.id
      continue
    }
    if step.visit == Printers then {
      hash.word g (u32 printers.len)
      for target in printers { hash.edge g (FUNCTIONS + target) }
      continue
    }
    if step.visit == Arms then {
      hash.word g (boot.count tree step.id)
      if step.id != 0 then top = instance.save work top Step { step.id, Siblings }
      continue
    }
    if step.visit == ArmValue then {
      let arm = tree.nodes[int step.id]
      hash.word g (boot.count tree arm.a)
      top = instance.save work top Step { arm.b, Single }
      continue
    }
    if step.id == 0 then {
      hash.put g 0
      continue
    }
    let n = types.operand tree step.id
    if (step.visit == Siblings || step.visit == Heads || step.visit == Arguments) && n.next != 0 then top = instance.save work top Step { n.next, step.visit }
    if step.visit == Siblings then {
      let slot = calls[int step.id]
      if slot >= instance.TYPE_WORD && slot != instance.LENGTH then {
        let _ = words g t (slot - instance.TYPE_WORD) true
        continue
      }
    }
    if step.visit == Arguments then {
      if n.kind == parse.Named then {
        let position = calls[int step.id]
        if position == 0 then {
          types.fail t "unchecked initializer in code hash"
          return
        }
        hash.put g 1
        hash.word g (position - 1)
        top = instance.save work top Step { n.a, Single }
        continue
      }
      hash.put g 0
    }
    if step.visit == Heads then {
      if calls[int step.id] != 0 then {
        hash.put g 1
        constructor g t tree n calls[int step.id]
        continue
      }
      if n.kind == parse.Name && tree.refs[int n.token] == 0 then {
        hash.put g 0
        token g (types.spelling tree n)
        continue
      }
      hash.put g 2
    }
    match n.kind {
      parse.Name => {
        let slot = tree.refs[int n.token]
        if slot == 0 then {
          let letter = calls[int step.id]
          if letter != 0 then {
            hash.put g 8
            hash.word g (letter - 1)
          } else {
            hash.put g 9
            token g (types.spelling tree n)
          }
          continue
        }
        if slot <= 0x80000000 then {
          let index = fold.declaration tree n
          if index < 0 then {
            types.fail t "unresolved declaration in code hash"
            return
          }
          let kind = tree.nodes[int tree.definitions[index].node].kind
          if kind == parse.Type then {
            hash.put g 7
            constructor g t tree n calls[int step.id]
            continue
          }
          if kind != parse.Constant && kind != parse.Global && kind != parse.Persist then {
            types.fail t "unsupported declaration in code hash"
            return
          }
          hash.put g 6
          hash.edge g (globals + u32 index)
          continue
        }
        hash.put g 1
        hash.word g (slot - 0x80000000)
      }
      parse.Integer | parse.Decimal => {
        if n.a != 0 then {
          let ty, v = instance.quantity t tree n
          if (instance.outer t ty).kind == types.Int && v.negative == 0 then hash.put g 2 else {
            hash.put g 47
            put_type g t ty
          }
          hash.wide g (if v.negative == 0 then v.magnitude else 0xffffffffffffffff - v.magnitude + 1)
        } else if n.kind == parse.Decimal then {
          hash.put g 3
          token g (types.spelling tree n)
        } else {
          let v, ok = parse.unsigned (types.spelling tree n) 0xffffffffffffffff
          if !ok then types.fail t "invalid integer in code hash"
          hash.put g 2
          hash.wide g v
        }
      }
      parse.String => {
        hash.put g 4
        token g (types.spelling tree n)
      }
      parse.Boolean => {
        hash.put g 5
        hash.put g (if tree.input.tokens[int n.token].kind == lex.True then 1 else 0)
      }
      parse.Select => {
        hash.put g 31
        top = instance.save work top Step { n.a, Arms }
      }
      parse.Case => {
        hash.put g 32
        token g (types.spelling tree n)
        top = instance.save work top Step { n.c, Single }
        top = instance.save work top Step { boot.count tree n.d, Word }
        top = instance.save work top Step { n.b, Single }
        top = instance.save work top Step { n.a, Single }
      }
      parse.Match => {
        hash.put g 29
        top = instance.save work top Step { n.b, Arms }
        top = instance.save work top Step { n.a, Single }
      }
      parse.Arm => {
        hash.put g 30
        top = instance.save work top Step { step.id, ArmValue }
        if n.c == 0 then hash.put g 3 else {
          if tree.nodes[int n.c].next != 0 then {
            hash.put g 4
            hash.word g (boot.count tree n.c)
          }
          top = instance.save work top Step { n.c, Heads }
        }
      }
      parse.If | parse.IfLet => {
        hash.put g (if n.kind == parse.If then 27 else 28)
        top = instance.save work top Step { n.c, Single }
        top = instance.save work top Step { n.b, Single }
        top = instance.save work top Step { n.a, Single }
      }
      parse.Break | parse.Continue => hash.put g (if n.kind == parse.Break then 39 else 40)
      parse.Loop | parse.While => {
        hash.put g (if n.kind == parse.Loop then 33 else 34)
        if n.kind == parse.While then top = instance.save work top Step { n.b, Single }
        top = instance.save work top Step { n.a, Single }
      }
      parse.Assert | parse.Panic => {
        hash.put g (if n.kind == parse.Assert then 41 else 42)
        top = instance.save work top Step { n.a, Single }
      }
      parse.Return => {
        hash.put g 38
        top = instance.save work top Step { n.b, From }
        top = instance.save work top Step { n.a, Single }
      }
      parse.Unary | parse.Binary | parse.Prefix => {
        if n.kind == parse.Prefix && n.flags != 0 then {
          hash.put g (if n.flags == 3 then 45 else if n.b == 0 then 23 else 44)
          token g (types.spelling tree n)
          hash.put g n.flags
          let target = tree.nodes[int n.a]
          if n.flags != 1 then top = instance.save work top Step { step.id, StartEnd }
          if n.flags == 3 then {
            g.nodes[int owner].contextual = 1
            top = instance.save work top Step { step.id, StartBoot }
            top = instance.save work top Step { instance.program_head tree target, Single }
            continue
          }
          hash.edge g (FUNCTIONS + calls[int step.id])
          let first = if target.kind == parse.Call then target.b else u32 0
          hash.word g (list_length g t tree calls first)
          if first != 0 then top = instance.save work top Step { first, Siblings }
          continue
        }
        hash.put g (if n.kind == parse.Unary then 20 else if n.kind == parse.Binary then 21 else 22)
        token g (types.spelling tree n)
        if n.kind == parse.Binary then top = instance.save work top Step { n.b, Single }
        top = instance.save work top Step { n.a, Single }
      }
      parse.Construct => {
        constructor g t tree n calls[int step.id]
        hash.word g (boot.count tree n.a)
        if n.a != 0 then top = instance.save work top Step { n.a, Arguments }
      }
      parse.Field => {
        let position = calls[int step.id]
        if position == 0 then {
          types.fail t "unchecked field in code hash"
          return
        }
        if position == instance.LENGTH then hash.put g 12 else {
          hash.put g 11
          top = instance.save work top Step { position - 1, Word }
        }
        top = instance.save work top Step { n.a, Single }
      }
      parse.Index | parse.Range | parse.For | parse.Assign => {
        if n.kind == parse.For then hash.put g (if n.flags != 0 then 48 else 35) else hash.put g (if n.kind == parse.Index then 13 else if n.kind == parse.Range then 14 else 37)
        top = instance.save work top Step { n.b, Single }
        top = instance.save work top Step { n.a, Single }
      }
      parse.Call | parse.Block => {
        if n.kind == parse.Block then {
          hash.put g 19
          hash.word g (boot.count tree n.a)
        } else {
          let head = tree.nodes[int n.a]
          let word = types.spelling tree head
          if calls[int step.id] != 0 then {
            if tree.refs[int head.token] == 0 && lex.same word "prog" then {
              hash.put g 43
              hash.edge g (FUNCTIONS + calls[int step.id])
              continue
            }
            hash.put g 16
            hash.edge g (FUNCTIONS + calls[int step.id])
          } else if head.kind == parse.Name && tree.refs[int head.token] > 0x80000000 then {
            hash.put g 15
            hash.put g 1
            hash.word g (tree.refs[int head.token] - 0x80000000)
          } else if lex.same word "print" then {
            hash.put g 17
            top = instance.save work top Step { 0, Printers }
          } else if lex.same word "sourceof" then {
            let index = fold.declaration tree tree.nodes[int n.b]
            hash.put g 49
            for c in tree.definitions[index].hash { hash.put g c }
            continue
          } else if head.kind == parse.Name && tree.refs[int head.token] == 0 then {
            hash.put g 15
            hash.put g 9
            token g word
          } else {
            let index = fold.declaration tree head
            if index < 0 || tree.nodes[int tree.definitions[index].node].c != 0 then {
              types.fail t "unsupported call in code hash"
              return
            }
            let d = tree.definitions[index]
            hash.put g 15
            hash.put g 9
            token g tree.input.source[d.name..d.end]
            if calls[int n.a] != 0 then {
              types.expand t tree fields calls[int n.a]
              if t.error.len != 0 then return
              hash.edge g fields[0]
            }
          }
        }
        hash.word g (list_length g t tree calls n.b)
        if n.b != 0 then top = instance.save work top Step { n.b, Siblings }
      }
      parse.Multi | parse.Await => {
        hash.put g (if n.kind == parse.Multi then 10 else 24)
        hash.word g (boot.count tree n.a)
        top = instance.save work top Step { n.a, Siblings }
      }
      parse.Let => {
        hash.put g 36
        token g (types.spelling tree n)
        hash.word g (boot.count tree n.a)
        top = instance.save work top Step { n.b, Single }
      }
      _ => types.fail t "unsupported expression in code hash"
    }
  }
}

fn write g ref hash.Graph, id u32, t ref types.Table, tree ref types.Source, f instance.Function, calls slice u32, printers slice u32, globals u32, fields ref buffer u32 = {
  let decl = tree.nodes[int tree.definitions[int f.member].node]
  let sig = t.items[int f.signature]
  hash.put g 6
  token g (types.spelling tree decl)
  hash.put g (byte (decl.flags & 3))
  hash.word g (u32 f.arity)
  for i in 0..f.arity { put_type g t f.bindings[i] }
  signature g t sig.a
  signature g t sig.b
  if sig.a == 0 && sig.b == 0 then g.nodes[int id].entry = u16 (f.member + 1)
  if f.arity == 0 && sig.a != 0 && sig.b == 0 && t.items[int sig.a].b == 0 then {
    let arg = t.items[int sig.a].a
    if boot.transferable (instance.outer t arg).kind then {
      g.nodes[int id].entry = u16 (f.member + 1)
      types.expand t tree fields arg
      if t.error.len == 0 then hash.edge g fields[0]
    }
  }
  expression g t tree calls printers globals decl.c id fields
}

-- Use the same declaration order as the parsed files, independent
-- of the order in which the pack delivered the source groups.
-- Code generation resolves by declaration, even when several
-- declarations contribute the same direct requirement.
fn requirements out ref buffer Requirement, programs ref buffer hash.Identity, application bool, pins slice arr 32 byte, g ref hash.Graph, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot = {
  var order = buffer u32
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    if d.roles & (resolve.PROGRAM | resolve.BINARY) == 0 then continue
    var j = order.len
    push order (u32 i)
    while j > 0 && s.definitions[int order[j - 1]].node > d.node {
      order[j] = order[j - 1]
      j = j - 1
    }
    order[j] = u32 i
  }
  for member in order {
    let d = s.definitions[int member]
    var item = Requirement { member = member, binary = d.roles & resolve.BINARY != 0 }
    if item.binary then {
      if d.mark == 0 then continue
      item.digest = pins[int d.mark - 1]
    } else {
      let id = FUNCTIONS + d.mark
      if g.nodes[int id].index == 0 then {
        let _, issue = hash.compute g tree id
        if issue.len != 0 then {
          types.fail t issue
          return
        }
      }
      item.digest = g.nodes[int id].digest
    }
    if application then push programs hash.Identity { member, item.digest }
    var found = false
    for prev in out {
      if prev.binary == item.binary && hash.compare prev.digest item.digest == 0 then {
        found = true
        break
      }
    }
    if !found then push out item
  }
}

-- A reference covers the folded count or the string as written.
-- Only emit constants reached by the selected instance graph.
fn data g ref hash.Graph, t ref types.Table, tree ref types.Source, calls slice u32, printers slice u32, globals u32, index int, fields ref buffer u32, schemas slice hash.Identity = {
  let decl = tree.nodes[int tree.definitions[index].node]
  let value = t.values[index]
  let d = tree.definitions[index]
  if decl.kind == parse.Persist then {
    g.nodes[int globals + index].contextual = 1
    hash.put g (if decl.b == 0 then 5 else 9)
    if decl.b != 0 then token g (parse.spelling tree.input (int decl.b))
    token g tree.input.source[d.name..d.end]
    let ty = instance.field_type t tree decl 0
    put_type g t ty
    if d.roles & resolve.LIVE != 0 then {
      if value.placement == 0 then {
        types.fail t "missing persistent layout"
        return
      }
      for c in schemas[int value.placement - 1].digest { hash.put g c }
    } else {
      var w = shape.Writer { }
      if let schema = shape.digest w t tree ty false then { for c in schema { hash.put g c } }
    }
    return
  }
  if decl.kind == parse.Global then {
    hash.put g 4
    token g tree.input.source[d.name..d.end]
    put_type g t (instance.field_type t tree decl 0)
    expression g t tree calls printers globals decl.b (globals + u32 index) fields
    hash.word g 0
    return
  }
  hash.put g 3
  if instance.byte_constant tree decl then {
    hash.put g (byte types.Slice)
    hash.put g (byte types.Byte)
    let literal = tree.nodes[int decl.b]
    let text = types.spelling tree literal
    if literal.kind == parse.Blob then {
      hash.put g 10
      let digest = try std.base58.decode32 text[1..text.len - 1]
      for c in digest { hash.put g c }
    } else token g text
  } else if value.state == fold.FOLDED then {
    hash.put g (byte (fold.scalar t tree decl.a 0 false))
    hash.wide g (if value.negative == 0 then value.magnitude else 0xffffffffffffffff - value.magnitude + 1)
  } else types.fail t "unsupported constant in code hash"
}

-- Install this instance's exceptions for one body and then restore
-- the common decisions for the next instance, in any traversal order.
fn swap_slots f instance.Function, slots view u32 = {
  var i = int f.first_slot
  while i < int f.end_slot {
    let node = int slots[i]
    let saved = slots[node]
    slots[node] = slots[i + 1]
    slots[i + 1] = saved
    i = i + 2
  }
}

-- Queue only the selected targets. A nominal instance that an
-- erased call bypasses consumes no hash bytes or graph edges.
-- The hash covers every rooted concrete printer even when a
-- literal-only print needs no calls. Generic replacements have
-- instances only at their selected uses and are never rooted.
fn bodies g ref hash.Graph, q ref instance.Queue, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, sites slice instance.Call, slots view u32, fields ref buffer u32, schemas slice hash.Identity = {
  var printers = buffer resolve.PRINTERS u32
  for index in 0..resolve.PRINTERS {
    let owner = (bind.lookup b s tree.input (resolve.printer_name index)).owner
    if owner == 0 then continue
    let fnc = instance.Function { member = owner - 1 }
    let id = instance.lookup q fnc (instance.bucket fnc)
    if id != 0 && q.functions[int id - 1].arity == 0 then push printers id
  }
  let globals = FUNCTIONS + 1 + u32 q.functions.len
  var work = buffer u32
  push work (FUNCTIONS + 1)
  for d in s.definitions { if d.roles & resolve.PROGRAM != 0 then push work (FUNCTIONS + d.mark) }
  var i = 0
  while i < work.len && t.error.len == 0 && !g.overflow {
    let id = work[i]
    i = i + 1
    if g.nodes[int id].end != 0 then continue
    hash.begin g id
    if id < FUNCTIONS then {
      boot.named g t tree t.items[int (id - NAMED)] fields[0..0]
    } else if id >= globals then data g t tree slots printers[0..printers.len] globals (int (id - globals)) fields schemas else {
      let f = q.functions[int (id - FUNCTIONS) - 1]
      for j in f.first..f.end {
        let edge = sites[j]
        if edge.node == 0 then continue
        let target = instance.structural_target q t f edge.target
        if target == 0 then return
        slots[int edge.node] = target
      }
      swap_slots f slots
      write g id t tree f slots printers[0..printers.len] globals fields
      swap_slots f slots
    }
    hash.finish g id
    let n = g.nodes[int id]
    for j in int n.first..int n.stop {
      let target = g.edges[j].target
      if target > NAMED && g.nodes[int target].end == 0 then push work target
    }
  }
}

-- One call-site table for the syntax tree. Every direct call
-- overwrites its slot before the current body is written.
-- The runtime checks the argument independently of the target.
-- Retain its structural hash while the graph is still available.
-- Definition indices fit below NAMED. Key interfaces by type above it.
-- A typed start already named this structural type in the
-- function graph. A nullary start uses the unit interface.
fn digest digests ref buffer arr 32 byte, deps ref buffer Requirement, programs ref buffer hash.Identity, application bool, q ref instance.Queue, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, sites slice instance.Call, calls view u32, pins slice arr 32 byte, fields ref buffer u32, schemas slice hash.Identity -> arr 32 byte = {
  var g = hash.create (int FUNCTIONS + 1 + q.functions.len + s.definitions.len) 524288
  for i in 0..q.buckets.len { q.buckets[i] = 0 }
  for i in 0..q.functions.len { instance.index_plain q t i }
  bodies g q t tree b s sites calls fields schemas
  if t.error.len != 0 then return arr 32 byte
  if application then types.expand t tree fields (types.intern t types.Unit 0 0)
  boot.write g t tree fields[0..fields.len]
  if t.error.len != 0 then return arr 32 byte
  let result, issue = hash.compute g tree (FUNCTIONS + 1)
  if issue.len != 0 then types.fail t issue else {
    requirements deps programs application pins g t tree s
    if application && t.error.len == 0 then for ty in t.items {
      if ty.variable then continue
      var arg = ty.plain
      if ty.kind == types.Prog || ty.kind == types.Program then arg = t.items[int ty.a].plain else {
        if ty.kind != types.Unit && (arg == 0 || g.nodes[int arg].index == 0 || !boot.transferable ty.kind) then continue
      }
      if arg == 0 || g.nodes[int arg].end == 0 then continue
      if g.nodes[int arg].index == 0 then {
        let _, why = hash.compute g tree arg
        if why.len != 0 then {
          types.fail t why
          return arr 32 byte
        }
      }
      push programs hash.Identity { NAMED + arg, g.nodes[int arg].digest }
    }
    for j in 0..q.functions.len { push digests g.nodes[int FUNCTIONS + j + 1].digest }
  }
  result
}
