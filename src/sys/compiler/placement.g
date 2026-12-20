-- The fixed prefix of a value follows the natural alignment of its
-- fields. A holder has a fixed header but owns slice elements behind
-- it. Sized and growable values have no inline extent.
const FIXED byte = 0

const HELD byte = 1
const SIZED byte = 2
const GROW byte = 3
const REFERENCE byte = 1
const HANDLE byte = 2
const LINK byte = 4
const SLICE byte = 8
const OBJECT byte = 16

type Value = rec
  size u32,
  alignment byte,
  shape byte,
  flags byte,
  state byte

fn width kind types.Kind -> byte = match kind {
  types.Byte | types.Bool | types.I8 => 1
  types.U16 | types.I16 => 2
  types.U32 | types.I32 | types.F32 | types.Link => 4
  _ => 8
}

fn aligned size int, a byte -> int = {
  if a == 0 then return size
  (size + int a - 1) / int a * int a
}

fn extent t ref types.Table, size int -> u32 = {
  if size > 0xffffffff then {
    types.reject t 4 "layout exceeds 4294967295 bytes"
    return 0
  }
  u32 size
}

type Visit = rec
  id u32,
  cursor u32,
  arm u32,
  field u32,
  size int,
  alignment byte,
  value Value

-- Consume fields in declaration order, pausing for a missing layout.
-- Finish each variant before looking at the next one's fields so a
-- later child cannot hide an earlier placement or extent error.
fn aggregate t ref types.Table, tree ref types.Source, ty types.Type, fields slice u32, values slice Value, v ref Visit -> u32 = {
  let body = tree.nodes[int tree.nodes[int ty.a].a]
  let record = body.kind == parse.Record
  if v.value.alignment == 0 then {
    v.value.alignment = 1
    v.arm = body.a
    v.cursor = ty.first
    if record && v.arm == 0 then v.value.size = 1
  }
  while v.arm != 0 && t.error.len == 0 {
    if v.alignment == 0 then {
      v.alignment = 1
      v.field = if record then v.arm else tree.nodes[int v.arm].a
    }
    while v.field != 0 {
      let child = fields[int v.cursor]
      let item = values[int child]
      if item.state != 2 then return child
      v.cursor = v.cursor + 1
      v.field = tree.nodes[int v.field].next
      if item.shape >= SIZED && v.field != 0 then {
        types.reject t 25 "variable-size field before the last field"
        return 0
      }
      if item.shape > v.value.shape then v.value.shape = item.shape
      if item.alignment > v.alignment then v.alignment = item.alignment
      v.value.flags = v.value.flags | item.flags
      v.size = aligned v.size item.alignment + int item.size
    }
    let bytes = extent t (aligned v.size v.alignment)
    if bytes > v.value.size then v.value.size = bytes
    if v.alignment > v.value.alignment then v.value.alignment = v.alignment
    v.arm = if record then 0 else tree.nodes[int v.arm].next
    v.size = 0
    v.alignment = 0
  }
  if !record then {
    let tag = if body.b == 0 then byte 1 else width (types.scalar (types.spelling tree tree.nodes[int body.b]))
    let payload = aligned (int tag) v.value.alignment
    if tag > v.value.alignment then v.value.alignment = tag
    v.value.size = extent t (aligned (payload + int v.value.size) v.value.alignment)
  }
  0
}

fn measure t ref types.Table, tree ref types.Source, ty types.Type, aggregate_value Value, values slice Value -> Value = {
  let k = ty.kind
  let a = width k
  var out = Value { size = u32 a, alignment = a }
  match k {
    types.Named => out = aggregate_value
    types.Unit | types.Never | types.Function => out = Value { alignment = 1 }
    types.Prog => out = Value { size = 32, alignment = 1 }
    types.Cell | types.Cap | types.Program | types.Send | types.Receive | types.Task | types.Opened => out.flags = HANDLE
    types.Link => out.flags = LINK
    types.Ref => {
      out.flags = REFERENCE
      if t.items[int ty.a].kind == types.Slice then types.reject t 25 "reference to a slice"
    }
    types.View => {
      out.size = 16
      out.flags = REFERENCE
    }
    types.Slice | types.Object | types.Optional | types.Packed | types.Fixed | types.Bound | types.Array | types.Buffer => {
      let item = values[int ty.a]
      if k == types.Object then {
        if item.flags & (REFERENCE | SLICE | HANDLE | OBJECT) != 0 then types.reject t 25 "object requires a persistent payload without owned fields"
        out.size = 16
        out.flags = OBJECT
      } else if k == types.Optional then {
        out = item
        let inner = t.items[int ty.a].kind
        if inner != types.Ref && inner != types.Link && inner != types.View then out.size = extent t (aligned (int item.size + int item.alignment) item.alignment)
      } else if k == types.Packed then {
        out = item
        if out.shape < SIZED then out.shape = SIZED
      } else if k == types.Slice then {
        if item.shape != FIXED then types.reject t 26 "variable-size slice elements" else if item.flags != 0 then types.reject t 25 "slice element holds a borrow, link, handle or object"
        out.size = 16
        out.flags = SLICE
      } else if k == types.Fixed || k == types.Bound then {
        out = item
        if k == types.Bound && item.shape != FIXED then types.reject t 25 "element has no inline size"
        let bytes = u64 item.size * u64 ty.b
        if bytes > 0xffffffff then types.reject t 4 "layout exceeds 4294967295 bytes" else if k == types.Fixed then out.size = u32 bytes else {
          out.alignment = 8
          out.size = extent t (aligned (8 + int bytes) 8)
        }
        if item.shape >= SIZED then types.reject t 26 "variable-size array elements"
      } else {
        if item.shape >= SIZED then types.reject t 26 "variable-size elements"
        out.flags = item.flags & (REFERENCE | HANDLE | SLICE | OBJECT)
        out.shape = if k == types.Buffer then GROW else SIZED
      }
    }
    types.Byte | types.Bool | types.I8 | types.I16 | types.U16 | types.I32 | types.U32 | types.Int | types.U64 | types.Float | types.F32 => { }
    _ => types.fail t "unsupported declaration layout"
  }
  if out.flags & SLICE != 0 && k != types.Slice && k != types.Buffer then {
    let base = if k == types.Optional then t.items[int ty.a] else ty
    let record = base.kind == types.Named && tree.nodes[int tree.nodes[int base.a].a].kind == parse.Record
    if (record || k == types.Fixed) && out.shape <= HELD then out.shape = HELD else types.reject t 26 "unsupported slice holder"
  }
  if out.shape >= SIZED then {
    out.size = 0
    out.alignment = 0
  }
  out.state = 2
  out
}

-- Boot identity follows every type edge. Only inline containment
-- needs a child's layout. A reference or link ends this walk.
fn layout t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, root u32 = {
  if t.error.len != 0 then return
  let id = t.items[int root].plain
  if int id < values.len && values[int id].state == 2 then return
  types.expand t tree fields id
  while values.len < t.items.len { push values Value { } }
  var stack = arr 65 Visit
  stack[0].id = id
  var depth = 1
  while depth != 0 && t.error.len == 0 {
    let v = stack[depth - 1]
    let ty = t.items[int v.id]
    values[int v.id].state = 1
    var child = u32 0
    match ty.kind {
      types.Named => child = aggregate t tree ty fields[0..fields.len] values[0..values.len] stack[depth - 1]
      types.Optional | types.Packed | types.Fixed | types.Bound | types.Array | types.Buffer | types.Slice | types.Object => {
        if values[int ty.a].state != 2 then child = ty.a
      }
      _ => { }
    }
    if child != 0 then {
      let state = values[int child].state
      if state == 1 then types.reject t 25 "type contains itself" else if state == 0 then {
        if depth == stack.len then {
          types.reject t 4 "types nest deeper than 64"
          return
        }
        stack[depth] = Visit { id = child }
        depth = depth + 1
      }
    } else {
      values[int v.id] = measure t tree ty stack[depth - 1].value values[0..values.len]
      depth = depth - 1
    }
  }
}

-- A shared declaration may occur earlier in a named child.
-- Placement belongs to the executable whose cells will run it.
fn definitions t ref types.Table, tree ref types.Source, fields ref buffer u32, executable slice u32 = {
  var values = buffer Value
  let count = if executable.len == 0 then tree.program.len else executable.len
  for i in 0..count {
    let member = if executable.len == 0 then tree.program[i] else executable[i]
    let d = tree.definitions[int member]
    if d.roles & resolve.LIVE == 0 then continue
    let n = tree.nodes[int d.node]
    if n.kind != parse.Global && n.kind != parse.Persist && (n.kind != parse.Type || n.b != 0) then continue
    t.member = member
    t.statement = 0
    let start = t.items.len
    let k = tree.nodes[int n.a].kind
    let ty = if k == parse.Record || k == parse.Enumeration then types.intern t types.Named d.node 0 else types.read t tree n.a 0
    types.normalize t tree start
    layout t tree fields values ty
    if t.error.len != 0 then return
    if n.kind == parse.Persist then {
      let item = values[int t.items[int ty].plain]
      if item.flags & (REFERENCE | HANDLE) != 0 then {
        types.reject t 24 "persistent root holds a reference or handle"
        return
      }
      if !instance.has_zero t tree ty false then {
        types.reject t 33 "persistent root has no zero value"
        return
      }
    }
  }
}
