-- The code hash format in lang/hash.c. The preimage has no traversal
-- IDs. A call leaves a reference to the selected concrete instance.
-- Structural boot nodes use type IDs in the first 65536 slots.
const FUNCTIONS u32 = 65536

fn token g ref hash.Graph, text str = {
  hash.word g (u32 text.len)
  for c in text { hash.put g c }
}

-- Unlike the structural boot graph, code writes types inline and
-- erases the argument of a program identity or capability.
fn put_type g ref hash.Graph, t ref types.Table, start u32 = {
  var id = start
  while id != 0 && t.error.len == 0 {
    let x = t.items[int id]
    if x.kind == types.Alias then {
      id = x.first
      continue
    }
    hash.put g (byte x.kind)
    match x.kind {
      types.Fixed | types.Bound => hash.wide g (u64 x.b)
      types.Prog | types.Program => return
      types.Cap => {
        hash.put g (byte x.a)
        return
      }
      types.Named | types.Function | types.Tuple | types.List | types.Variable | types.Invalid => {
        types.fail t "unsupported type in code hash"
        return
      }
      _ => { }
    }
    id = x.a
  }
}

fn signature g ref hash.Graph, t ref types.Table, head u32 = {
  var list = head
  var n = u32 0
  while list != 0 {
    n = n + 1
    list = t.items[int list].b
  }
  hash.word g n
  list = head
  while list != 0 {
    put_type g t t.items[int list].a
    list = t.items[int list].b
  }
}

type Step = rec id u32, siblings bool

fn expression g ref hash.Graph, t ref types.Table, tree ref types.Source, calls slice u32, body u32 = {
  var work = buffer Step
  push work Step { body, false }
  var top = 1
  while top != 0 && t.error.len == 0 && !g.overflow {
    top = top - 1
    let step = work[top]
    let n = tree.nodes[int step.id]
    if step.siblings && n.next != 0 then top = instance.save work top Step { n.next, true }
    match n.kind {
      parse.Name => {
        let slot = tree.refs[int n.token]
        if slot <= 0x80000000 then {
          types.fail t "expected a local in code hash"
          return
        }
        hash.put g 1
        hash.word g (slot - 0x80000000)
      }
      parse.Integer => {
        let v, ok = parse.unsigned (types.spelling tree n) 0xffffffffffffffff
        if !ok || n.a != 0 then types.fail t "invalid integer in code hash"
        hash.put g 2
        hash.wide g v
      }
      parse.String => {
        hash.put g 4
        token g (types.spelling tree n)
      }
      parse.Boolean => {
        hash.put g 5
        hash.put g (if tree.input.tokens[int n.token].kind == lex.True then 1 else 0)
      }
      parse.Index | parse.Range => {
        hash.put g (if n.kind == parse.Index then 13 else 14)
        top = instance.save work top Step { n.b, false }
        top = instance.save work top Step { n.a, false }
      }
      parse.Call | parse.Block => {
        if n.kind == parse.Block then {
          hash.put g 19
          hash.word g (boot.count tree n.a)
        } else if calls[int step.id] != 0 then {
          hash.put g 16
          hash.edge g (FUNCTIONS + calls[int step.id])
        } else {
          let head = tree.nodes[int n.a]
          if !lex.same (types.spelling tree head) "sourceof" then {
            types.fail t "unsupported call in code hash"
            return
          }
          let index = fold.declaration tree tree.nodes[int n.b]
          hash.put g 49
          for c in tree.definitions[index].hash { hash.put g c }
          continue
        }
        hash.word g (boot.count tree n.b)
        if n.b != 0 then top = instance.save work top Step { n.b, true }
      }
      parse.Let => {
        hash.put g 36
        token g (types.spelling tree n)
        hash.word g (boot.count tree n.a)
        top = instance.save work top Step { n.b, false }
      }
      _ => types.fail t "unsupported expression in code hash"
    }
  }
}

fn write g ref hash.Graph, t ref types.Table, tree ref types.Source, f instance.Function, calls slice u32, fields ref buffer u32 = {
  let decl = tree.nodes[int tree.definitions[int f.member].node]
  let sig = t.items[int f.signature]
  hash.put g 6
  token g (types.spelling tree decl)
  hash.put g (byte (decl.flags & 3))
  hash.word g (u32 f.arity)
  for i in 0..f.arity { put_type g t f.bindings[i] }
  signature g t sig.a
  signature g t sig.b
  if f.arity == 0 && sig.a != 0 && sig.b == 0 && t.items[int sig.a].b == 0 then {
    let arg = t.items[int sig.a].a
    if boot.transferable (instance.outer t arg).kind then {
      types.expand t tree fields arg t.items.len types.Boot
      if t.error.len == 0 then hash.edge g fields[0]
    }
  }
  expression g t tree calls decl.c
}

-- C checks generic bodies again after erasing names. Lookup then
-- selects the last structurally equivalent target. Select those
-- edges while writing, leaving the original non-generic calls intact.
fn structural q ref instance.Queue, t ref types.Table = {
  for i in 0..q.buckets.len { q.buckets[i] = 0 }
  for i in 0..q.functions.len {
    var f = q.functions[i]
    for j in 0..f.arity { f.bindings[j] = t.items[int f.bindings[j]].plain }
    let slot = instance.bucket f
    f.next = q.buckets[slot]
    q.functions[i] = f
    q.buckets[slot] = u32 (i + 1)
  }
}

-- Queue only the selected targets. A nominal instance that an
-- erased call bypasses consumes no hash bytes or graph edges.
fn bodies g ref hash.Graph, q ref instance.Queue, t ref types.Table, tree ref types.Source, sites slice instance.Call, slots view u32, fields ref buffer u32 = {
  var work = buffer u32
  push work 1
  var i = 0
  while i < work.len && t.error.len == 0 && !g.overflow {
    let id = work[i]
    i = i + 1
    if g.nodes[int (FUNCTIONS + id)].end != 0 then continue
    let f = q.functions[int id - 1]
    for j in f.first..f.end {
      let edge = sites[j]
      if edge.node == 0 then continue
      var target = edge.target
      let callee = q.functions[int target - 1]
      if f.arity != 0 && callee.arity != 0 then {
        target = instance.lookup q callee (instance.bucket callee)
        if target == 0 then {
          types.fail t "missing structural instance"
          return
        }
      }
      slots[int edge.node] = target
      push work target
    }
    hash.begin g (FUNCTIONS + id)
    write g t tree f slots fields
    hash.finish g (FUNCTIONS + id)
  }
}

fn digest digests ref buffer arr 32 byte, q ref instance.Queue, t ref types.Table, tree ref types.Source, sites slice instance.Call, fields ref buffer u32 -> arr 32 byte = {
  var g = hash.create (2 * int FUNCTIONS) 524288
  var calls = buffer u32
  for _ in 0..tree.nodes.len { push calls 0 }
  structural q t
  bodies g q t tree sites calls[0..calls.len] fields
  if t.error.len != 0 then return arr 32 byte
  boot.write g t tree fields[0..fields.len]
  if t.error.len != 0 then return arr 32 byte
  let result, issue = hash.compute g (FUNCTIONS + 1)
  if issue.len != 0 then types.fail t issue else {
    for j in 0..q.functions.len { push digests g.nodes[int FUNCTIONS + j + 1].digest }
  }
  result
}
