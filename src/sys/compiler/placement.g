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

-- Consecutive variants share one field list. Each starts at offset
-- zero within the payload and contributes its own tail padding.
fn aggregate t ref types.Table, tree ref types.Source, ty types.Type, fields slice u32, values slice Value -> Value = {
  let body = tree.nodes[int tree.nodes[int ty.a].a]
  let record = body.kind == parse.Record
  var out = Value { alignment = 1 }
  if record && body.a == 0 then {
    out.size = 1
    return out
  }
  var index = int ty.first
  var arm = body.a
  while arm != 0 && t.error.len == 0 {
    var field = if record then arm else tree.nodes[int arm].a
    var size = 0
    var a = byte 1
    while field != 0 {
      let item = values[int fields[index]]
      index = index + 1
      field = tree.nodes[int field].next
      if item.shape >= SIZED && field != 0 then types.reject t 25 "variable-size field before the last field"
      if item.shape > out.shape then out.shape = item.shape
      if item.alignment > a then a = item.alignment
      out.flags = out.flags | item.flags
      size = aligned size item.alignment + int item.size
    }
    let bytes = extent t (aligned size a)
    if bytes > out.size then out.size = bytes
    if a > out.alignment then out.alignment = a
    arm = if record then 0 else tree.nodes[int arm].next
  }
  if !record then {
    let tag = if body.b == 0 then byte 1 else width (types.scalar (types.spelling tree tree.nodes[int body.b]))
    let payload = aligned (int tag) out.alignment
    if tag > out.alignment then out.alignment = tag
    out.size = extent t (aligned (payload + int out.size) out.alignment)
  }
  out
}

fn measure t ref types.Table, tree ref types.Source, ty types.Type, fields slice u32, values slice Value -> Value = {
  let k = ty.kind
  let a = width k
  var out = Value { size = u32 a, alignment = a }
  match k {
    types.Named => out = aggregate t tree ty fields values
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
        if item.flags & (REFERENCE | HANDLE | OBJECT) != 0 then types.reject t 25 "object requires a persistent payload without owned fields"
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
        out.flags = REFERENCE | SLICE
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

type Visit = rec id u32, cursor u32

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
      types.Named => { if v.cursor < ty.count then child = fields[int (ty.first + v.cursor)] }
      types.Optional | types.Packed | types.Fixed | types.Bound | types.Array | types.Buffer | types.Slice | types.Object => {
        if v.cursor == 0 then child = ty.a
      }
      _ => { }
    }
    if child != 0 then {
      stack[depth - 1].cursor = v.cursor + 1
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
      values[int v.id] = measure t tree ty fields[0..fields.len] values[0..values.len]
      depth = depth - 1
    }
  }
}

fn definitions t ref types.Table, tree ref types.Source, fields ref buffer u32 = {
  var values = buffer Value
  for member in tree.program {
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
  }
}
