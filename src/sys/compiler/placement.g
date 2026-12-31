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
const CAPABILITY byte = 32

-- Tuple storage can carry an address into a message without
-- making the tuple itself a reference for slice element checks.
const ADDRESS byte = 64

-- A completed tuple has a fixed header even when its components
-- need separate stacks. Only an optional preserves that distinction.
const COMPLETE byte = 2

-- A variable-size collection owns its elements. Their links
-- pin a copied part but do not pin the collection as a whole.
const NESTED_LINKS byte = 8

-- Only numbers and their fixed arrays and nonempty records
-- can be read from a raw mapping. One non-plain field excludes
-- the entire record, just like a reference or handle does.
const NONPLAIN byte = 128

-- In Value.laid, beside the marks of the last checks: a message type that
-- was refused, once.
const REFUSED byte = 4

type Value = rec
  size u32,
  alignment byte,
  shape byte,
  flags byte,
  state byte,
  parts byte,
  laid byte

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

-- Saturate before converting the unsigned product to int.
fn array_bytes ty types.Type, size u32 -> int = {
  let bytes = u64 size * u64 ty.b
  if bytes > 0xffffffff then return 0x100000000
  if ty.kind == types.Fixed then int bytes else aligned (8 + int bytes) 8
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
  apart bool,
  value Value

-- Consume fields in declaration order, pausing for a missing layout.
-- Finish each variant before looking at the next one's fields so a
-- later child cannot hide an earlier placement or extent error.
fn aggregate t ref types.Table, tree ref types.Source, ty types.Type, fields slice u32, values slice Value, v ref Visit -> u32 = {
  if ty.variable then {
    v.value.alignment = 1
    return 0
  }
  let body = tree.nodes[int tree.nodes[int ty.a].a]
  let record = body.kind == parse.Record
  if v.value.alignment == 0 then {
    v.value.alignment = 1
    v.arm = body.a
    v.cursor = ty.first
    if !record || v.arm == 0 then v.value.flags = NONPLAIN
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
      if item.state < COMPLETE then return child
      v.cursor = v.cursor + 1
      v.field = tree.nodes[int v.field].next
      if item.shape >= SIZED && v.field != 0 then {
        types.detail t 25 "variable-size field before the last field" 0 0 v.id
        if !types.collect t then return 0
      }
      if item.shape == GROW && v.value.shape == GROW then types.detail t 26 "multiple growable parts" 0 0 v.id
      if item.parts != 0 && !v.apart then {
        v.apart = true
        types.detail t 26 "variable-size tuple field" 0 0 v.id
        if !types.collect t then return 0
      }
      if item.shape > v.value.shape then v.value.shape = item.shape
      if item.alignment > v.alignment then v.alignment = item.alignment
      v.value.flags = v.value.flags | item.flags
      if item.state & NESTED_LINKS != 0 then v.value.state = NESTED_LINKS
      v.size = aligned v.size item.alignment + int item.size
    }
    let bytes = extent t (aligned v.size v.alignment)
    if bytes > v.value.size then v.value.size = bytes
    if v.alignment > v.value.alignment then v.value.alignment = v.alignment
    v.arm = if record then 0 else tree.nodes[int v.arm].next
    v.size = 0
    v.alignment = 0
    v.apart = false
  }
  if !record then {
    let tag = if body.b == 0 then byte 1 else width (types.scalar (types.spelling tree tree.nodes[int body.b]))
    let payload = aligned (int tag) v.value.alignment
    if tag > v.value.alignment then v.value.alignment = tag
    v.value.size = extent t (aligned (payload + int v.value.size) v.value.alignment)
  }
  0
}

-- said once, here, and not by every type around it
fn measure t ref types.Table, tree ref types.Source, ty types.Type, aggregate_value Value, values slice Value -> Value = {
  let k = ty.kind
  let a = width k
  var out = Value { size = u32 a, alignment = a }
  match k {
    types.Named | types.Tuple => out = aggregate_value
    types.Unit | types.Never | types.Range | types.Function | types.Variable | types.Unbound => out = Value { alignment = 1 }
    types.Prog => out = Value { size = 32, alignment = 1 }
    types.Cell | types.Cap | types.Program | types.Send | types.Receive => out.flags = HANDLE | CAPABILITY
    types.Task => out.flags = HANDLE
    types.Opened => out.flags = HANDLE | OBJECT
    types.Link => out.flags = LINK
    types.Ref => {
      out.flags = REFERENCE | ADDRESS
      if t.items[int ty.a].kind == types.Slice then types.reject t 25 "reference to a slice"
    }
    types.View => {
      out.size = 16
      out.flags = REFERENCE | ADDRESS
    }
    types.Slice | types.Object | types.Optional | types.Packed | types.Fixed | types.Bound | types.Array | types.Buffer => {
      let item = values[int ty.a]
      if item.parts != 0 && k != types.Optional && k != types.Packed then {
        t.actual = types.intern t k ty.a ty.b
        types.reject t 26 "variable-size tuple elements"
      }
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
        out.parts = 0
        if out.shape < SIZED then out.shape = SIZED
      } else if k == types.Slice then {
        if item.shape != FIXED then types.reject t 26 "variable-size slice elements" else if item.flags & (REFERENCE | SLICE | HANDLE | LINK | OBJECT) != 0 then types.reject t 25 "slice element holds a borrow, link, handle or object"
        out.size = 16
        out.flags = SLICE
      } else if k == types.Fixed || k == types.Bound then {
        out = item
        if k == types.Bound && item.shape != FIXED then types.reject t 25 "element has no inline size"
        out.size = extent t (array_bytes ty item.size)
        if k == types.Bound then out.alignment = 8
        if k == types.Bound || item.shape >= SIZED then out.shape = FIXED
        if item.shape >= SIZED then {
          types.reject t 26 "variable-size array elements"
          out.size = 0
          out.alignment = 1
        }
      } else {
        if item.shape >= SIZED then types.reject t 26 "variable-size elements"
        out.flags = item.flags & (REFERENCE | HANDLE | SLICE | OBJECT | CAPABILITY | ADDRESS)
        if item.flags & LINK != 0 || item.state & NESTED_LINKS != 0 then out.state = NESTED_LINKS
        out.shape = if k == types.Buffer then GROW else SIZED
      }
    }
    types.Byte | types.Bool | types.I8 | types.I16 | types.U16 | types.I32 | types.U32 | types.Int | types.U64 | types.Float | types.F32 => { }
    _ => types.fail t "unsupported declaration layout"
  }
  if k != types.Fixed && k != types.Named && !instance.numeric k then out.flags = out.flags | NONPLAIN
  if out.flags & SLICE != 0 && k != types.Slice && k != types.Buffer then {
    let base = if k == types.Optional then t.items[int ty.a] else ty
    let record = base.kind == types.Named && tree.nodes[int tree.nodes[int base.a].a].kind == parse.Record
    if (record || k == types.Fixed) && out.shape <= HELD then out.shape = HELD else {
      types.reject t 26 "unsupported slice holder"
      out.flags = out.flags & 255 - SLICE
      t.refused_holder = true
    }
  }
  if out.shape >= SIZED then {
    out.size = 0
    out.alignment = 0
  }
  if k != types.Tuple && k != types.Optional then out.state = out.state & NESTED_LINKS
  out.state = out.state | COMPLETE
  out
}

-- Boot identity follows every type edge. Only inline containment
-- needs a child's layout. A reference or link ends this walk.
-- A tuple's variable-size components have independent stacks.
-- Only the pointer to each such component lives in the header.
-- A rejected type must not leave an in-progress ancestor in
-- the layout cache for the next independent declaration. A type
-- that contains itself is said once, for all that it is in.
fn layout t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, root u32 = {
  if t.error.len != 0 then return
  let id = t.items[int root].plain
  if int id < values.len && values[int id].state >= COMPLETE then return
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
      types.Tuple => {
        let part = ref stack[depth - 1]
        if part.cursor == 0 then part.value.alignment = 1
        while part.cursor < ty.count {
          let entry = fields[int (ty.first + part.cursor)]
          if values[int entry].state < COMPLETE then {
            child = entry
            break
          }
          let item = values[int entry]
          let count = int part.value.parts + (if item.shape != FIXED then 1 else int item.parts)
          part.value.parts = byte (if count > input.STACKS then input.STACKS + 1 else count)
          let width = if item.shape == FIXED then item.alignment else byte 8
          part.size = aligned part.size width + (if item.shape == FIXED then int item.size else 8)
          if width > part.value.alignment then part.value.alignment = width
          part.value.state = part.value.state | item.state & NESTED_LINKS
          part.value.flags = part.value.flags | item.flags & (HANDLE | CAPABILITY | OBJECT | ADDRESS | LINK)
          part.cursor = part.cursor + 1
        }
        if child == 0 then part.value.size = extent t (aligned part.size part.value.alignment)
      }
      types.Optional | types.Packed | types.Fixed | types.Bound | types.Array | types.Buffer | types.Slice | types.Object => {
        if values[int ty.a].state < COMPLETE then child = ty.a
      }
      _ => { }
    }
    if child != 0 then {
      let state = values[int child].state
      if state == 1 then types.detail t 25 "type contains itself" 0 0 child else if state == 0 then {
        if depth == stack.len then {
          types.reject t 4 "types nest deeper than 64"
          return
        }
        stack[depth] = Visit { id = child }
        depth = depth + 1
      }
    } else {
      values[int v.id] = measure t tree ty stack[depth - 1].value values[0..values.len]
      if t.error.len != 0 && (t.code == 4 || t.code == 25 || t.code == 26) && t.actual == 0 then {
        t.actual = v.id
        if ty.kind == types.Slice || ty.kind == types.Array || ty.kind == types.Buffer then {
          t.subject = u32 values[int ty.a].flags
          t.expected = u32 values[int ty.a].shape
        } else t.expected = u32 values[int v.id].shape
      }
      depth = depth - 1
    }
  }
  let said = types.recovering t && cyclic t
  for i in 0..depth {
    values[int stack[i].id] = if said then Value { alignment = 1, state = COMPLETE } else Value { }
  }
}

fn cyclic t ref types.Table -> bool = t.code == 25 && lex.same t.error[0..t.error.len] "type contains itself"

-- A channel transfers at most sixteen capabilities. Only a
-- record or fixed array gives every attachment a fixed offset.
-- Skip entire subtrees without capabilities, even for large arrays.
fn attachments t ref types.Table, tree ref types.Source, fields slice u32, values slice Value, root u32 = {
  var path = arr 65 u32
  var next = arr 65 u32
  var depth = 1
  var count = 0
  path[0] = root
  while depth != 0 && t.error.len == 0 {
    let slot = depth - 1
    let id = int path[slot]
    let ty = t.items[id]
    let i = next[slot]
    var child = u32 0
    if values[id].flags & CAPABILITY != 0 then {
      match ty.kind {
        types.Cap | types.Program | types.Cell | types.Send | types.Receive => {
          count = count + 1
          if count > 16 then types.reject t 4 "more than 16 capabilities in a message"
        }
        types.Optional => {
          match t.items[int ty.a].kind {
            types.Cap | types.Program | types.Cell | types.Send | types.Receive => {
              if i == 0 then child = ty.a
            }
            _ => types.reject t 25 "message capability has no fixed offset"
          }
        }
        types.Fixed => { if i < ty.b then child = ty.a }
        types.Named => {
          if tree.nodes[int tree.nodes[int ty.a].a].kind != parse.Record then types.reject t 25 "message capability has no fixed offset" else if i < ty.count then {
            child = fields[int (ty.first + i)]
            if values[int child].flags & CAPABILITY != 0 then {
              for j in 0..int i {
                if values[int fields[int ty.first + j]].shape >= SIZED then types.reject t 25 "message capability has no fixed offset"
              }
            }
          }
        }
        _ => types.reject t 25 "message capability has no fixed offset"
      }
    }
    if t.error.len != 0 && t.code == 25 then t.actual = root
    if child == 0 then depth = slot else {
      next[slot] = i + 1
      if values[int child].flags & CAPABILITY == 0 then continue
      if depth == path.len then {
        types.reject t 4 "types nest deeper than 64"
        return
      }
      path[depth] = child
      next[depth] = 0
      depth = depth + 1
    }
  }
}

-- A generic field or parameter can receive multiple results.
-- Check channels in tuple order after placing the whole tuple.
fn channels t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, seen ref buffer 256 u32, id u32 = {
  let root = t.items[int id]
  if root.kind != types.Tuple then {
    channel t tree fields values seen id
    return
  }
  var rest = buffer u32
  var depth = 0
  var list = root.a
  while (list != 0 || depth != 0) && t.error.len == 0 {
    if list == 0 then {
      depth = depth - 1
      list = rest[depth]
    }
    let item = t.items[int list]
    let ty = t.items[int item.a]
    if ty.kind == types.Tuple then {
      if item.b != 0 then depth = instance.save rest depth item.b
      list = ty.a
    } else {
      channel t tree fields values seen item.a
      list = item.b
    }
  }
}

-- A slice in a holder record owns its elements. A bare slice,
-- view, reference or owned object cannot cross a channel.
fn channel t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, seen ref buffer 256 u32, id u32 = {
  let ty = t.items[int id]
  if ty.kind != types.Send && ty.kind != types.Receive then return
  check_message t tree fields values seen ty.a
}

fn first_part t ref types.Table, fields slice u32, values slice Value, root u32, mask byte -> u32 = {
  var id = root
  for _ in 0..t.items.len {
    let ty = t.items[int id]
    var next = u32 0
    if ty.kind == types.Named || ty.kind == types.Tuple then {
      for i in 0..int ty.count {
        let field = fields[int ty.first + i]
        if values[int field].flags & mask != 0 then {
          next = field
          break
        }
      }
    } else if ty.kind == types.Fixed || ty.kind == types.Bound || ty.kind == types.Optional || ty.kind == types.Packed then next = ty.a
    if next == 0 then break
    id = next
  }
  id
}

-- The first reference in a type, one that a refused holder hides too.
fn first_reference t ref types.Table, tree ref types.Source, fields ref buffer u32, root u32, slices bool -> u32 = {
  var stack = buffer u32
  var seen = buffer bool
  var depth = instance.save stack 0 root
  while depth != 0 {
    depth = depth - 1
    let id = stack[depth]
    while seen.len <= int id { push seen false }
    if seen[int id] then continue
    seen[int id] = true
    let ty = t.items[int id]
    if ty.kind == types.Ref || ty.kind == types.View || slices && ty.kind == types.Slice then return id
    match ty.kind {
      types.Named | types.Tuple => {
        types.expand t tree fields id
        let named = t.items[int id]
        var i = int (named.first + named.count)
        while i > int named.first {
          i = i - 1
          depth = instance.save stack depth fields[i]
        }
      }
      types.Optional | types.Packed | types.Fixed | types.Bound | types.Array | types.Buffer => depth = instance.save stack depth ty.a
      _ => { }
    }
  }
  0
}

fn check_message t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, seen ref buffer 256 u32, message u32 = {
  for prior in seen { if prior == message then return }
  if int message < values.len && values[int message].laid & REFUSED != 0 then return
  loop {
    layout t tree fields values message
    if t.error.len == 0 then break
    if !lex.same t.error[0..t.error.len] "unsupported slice holder" || !types.collect t then return
  }
  let item = values[int message]
  let held = item.shape == HELD && t.items[int message].kind == types.Named
  if item.flags & OBJECT != 0 then {
    types.reject t 24 "object ownership and open handles are local to their table"
    return
  }
  let refused = item.flags & ADDRESS != 0 || !held && item.flags & SLICE != 0
  let id = if refused || t.refused_holder then first_reference t tree fields message (!held) else 0
  if refused || id != 0 then {
    values[int message].laid = values[int message].laid | REFUSED
    types.detail t 24 "message holds a reference" message 0 id
    return
  }
  if seen.len == 256 then {
    values[int message].laid = values[int message].laid | REFUSED
    types.reject t 4 "more than 256 message types"
    return
  }
  push seen message
  if item.flags & CAPABILITY != 0 then attachments t tree fields[0..fields.len] values[0..values.len] message
}

-- A mailbox carries messages across cells. Follow channel payloads as
-- well as inline fields. Recursive channel types can revisit the root.
fn mailbox_message t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, root u32 = {
  var pending = buffer u32
  var visited = buffer byte
  var depth = instance.save pending 0 root
  while depth != 0 && t.error.len == 0 {
    depth = depth - 1
    let id = pending[depth]
    while visited.len <= int id { push visited 0 }
    if visited[int id] != 0 then continue
    visited[int id] = 1
    let ty = t.items[int id]
    if ty.kind == types.Array then {
      layout t tree fields values ty.a
      if t.error.len != 0 then return
      let element = values[int ty.a]
      if element.shape == FIXED && element.flags & HANDLE == 0 then continue
    }
    layout t tree fields values id
    if t.error.len != 0 then return
    let item = values[int id]
    if item.shape >= SIZED then {
      t.actual = id
      types.reject t 29 "variable-size mailbox message"
      return
    }
    if item.flags & HANDLE == 0 then continue
    match ty.kind {
      types.Cap => {
        if ty.a == types.capability "Any" || ty.a == types.capability "Channel" then types.reject t 25 "capability stays in its cell"
      }
      types.Program | types.Cell => { }
      types.Named | types.Tuple => {
        for i in 0..int ty.count {
          depth = instance.save pending depth fields[int (ty.first + ty.count) - 1 - i]
        }
      }
      types.Fixed | types.Bound | types.Optional | types.Packed | types.Send | types.Receive => depth = instance.save pending depth ty.a
      _ => types.reject t 25 "handle stays in its cell"
    }
    if t.error.len != 0 then {
      t.actual = id
      t.subject = root
    }
  }
}

-- Each concrete record or enum gets the site of its first use.
-- A reference ends inline layout but still names its target. A type
-- argument can itself be an instance even if no field uses it.
type Step = enum#byte VisitType#0 | Declaration#1 | Finish#2

type Instance = rec id u32, member u16, step Step

type Concrete = rec
  id u16,
  member u16,
  statement u32,
  before u32

const VIA_ALIAS byte = 1
const DIRECT byte = 2
const QUEUED byte = 4

-- Read each declaration once, retaining aliases until site selection.
-- Inner str in Outer T is concrete at Outer. Inner T becomes
-- concrete at the use of Outer str.
fn pattern t ref types.Table, tree ref types.Source, node u32, stack ref buffer Instance, depth int -> int = {
  let decl = tree.nodes[int node]
  let member = types.member tree.definitions decl.token
  if t.values[member].placement != 0 then return depth
  t.values[member].placement = 1
  let start = t.items.len
  let bindings = types.parameters t tree decl
  let body = tree.nodes[int decl.a]
  var fields = buffer u32
  if body.kind == parse.Record || body.kind == parse.Enumeration then {
    types.nominal_fields t tree fields 524288 body bindings
  } else push fields (types.read t tree decl.a bindings)
  types.normalize t tree start
  var top = depth
  var i = fields.len
  while i != 0 {
    i = i - 1
    top = instance.save stack top Instance { fields[i], u16 member, VisitType }
  }
  top
}

-- An alias needs the identity of a record, but defers its body.
-- A later direct use of the same type can still demand that body.
-- An argument may itself use this declaration. Visit it
-- before claiming the first use of the declaration body.
-- Only the declaration breaks recursion. Its fields can name
-- the same concrete type before the enclosing use finishes.
fn instances t ref types.Table, tree ref types.Source, first Instance, queued ref buffer byte, pending ref buffer Concrete = {
  var stack = buffer Instance
  var depth = instance.save stack 0 first
  while depth != 0 && t.error.len == 0 {
    depth = depth - 1
    let current = stack[depth]
    if current.step == Declaration then {
      depth = pattern t tree current.id stack depth
      continue
    }
    let i = int current.id
    let ty = t.items[i]
    while queued.len <= i { push queued 0 }
    let decl = tree.nodes[int tree.definitions[int current.member].node]
    let k = tree.nodes[int decl.a].kind
    let alias = decl.kind == parse.Type && k != parse.Record && k != parse.Enumeration
    let mask = if alias then VIA_ALIAS else DIRECT
    if queued[i] & mask != 0 then continue
    if current.step == Finish then {
      queued[i] = queued[i] | mask
      if ty.kind == types.Named && ty.b != 0 && !ty.variable && queued[i] & QUEUED == 0 then {
        queued[i] = queued[i] | QUEUED
        let statement = if u32 current.member == t.member then t.statement else u32 0
        push pending Concrete { u16 ty.plain, current.member, statement, 0 }
      }
      continue
    }
    stack[depth].step = Finish
    depth = depth + 1
    if ty.kind == types.Named || ty.kind == types.Alias then {
      if !alias || ty.kind == types.Alias then depth = instance.save stack depth Instance { ty.a, current.member, Declaration }
      if ty.b != 0 then depth = instance.save stack depth Instance { ty.b, current.member, VisitType }
    } else if ty.kind != types.Cap && ty.kind != types.Variable then {
      if (ty.kind == types.List || ty.kind == types.Function) && ty.b != 0 then depth = instance.save stack depth Instance { ty.b, current.member, VisitType }
      if ty.a != 0 then depth = instance.save stack depth Instance { ty.a, current.member, VisitType }
    }
  }
}

fn messages t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, seen ref buffer 256 u32, queued ref buffer byte, pending ref buffer Concrete, id u32 = {
  let aggregate_type = t.items[int id]
  for j in 0..int aggregate_type.count {
    let field = fields[int aggregate_type.first + j]
    if aggregate_type.b != 0 then instances t tree Instance { field, u16 t.member, VisitType } queued pending
    channels t tree fields values seen field
    if t.error.len != 0 then return
  }
}

-- An entry holds the schema, padded to a word, and the fixed value.
-- Subtract the KVT header and root header from KV_VALUE_MAX.
const ROOT_BYTES int = 1048576 - 41 - 40

fn persistent t ref types.Table, tree ref types.Source, fields slice u32, values slice Value, id u32, item Value, objects int, schemas ref buffer hash.Identity = {
  if item.flags & (REFERENCE | HANDLE) != 0 then {
    types.detail t 24 "persistent root holds a reference or handle" id 0 (first_part t fields values id (REFERENCE | HANDLE))
    return
  }
  if !instance.has_zero t tree id false then {
    types.detail t 33 "persistent root has no zero value" 0 0 id
    return
  }
  var w = shape.Writer { }
  if let digest = shape.digest w t tree id true then {
    if item.shape >= SIZED then {
      if objects >= 32 then {
        t.actual = id
        types.reject t 33 "more than 32 variable-size roots"
      }
    } else if int item.size > ROOT_BYTES - aligned w.bytes.len 8 then types.detail t 33 "persistent root exceeds its entry" item.size (u32 (ROOT_BYTES - aligned w.bytes.len 8)) id
    push schemas hash.Identity { t.member, digest }
  }
}

-- A shared declaration may occur earlier in a named child.
-- Placement belongs to the executable whose cells will run it.
-- For a root, placement indexes its checked schema even if no
-- hash edge reaches it.
-- A concrete record in a signature is first named at the
-- declaration, even if its callee receives the same type.
-- Signatures and declarations have first claim. Substitution
-- can also make a field concrete for the first time at a call.
-- Read discovery has finished. Reuse its mark for the bit
-- number, sharing the last bit as lang/stacks.c does.
fn definitions q ref instance.Queue, t ref types.Table, tree ref types.Source, fields ref buffer u32, executable slice u32, demanded slice u32, schemas ref buffer hash.Identity, values ref buffer Value, seen ref buffer 256 u32 = {
  var objects = 0
  var shrinkable = byte 0
  var queued = buffer byte
  var pending = buffer Concrete
  if q.functions.len != 0 then {
    let entry = q.functions[0].member
    let root = t.values[int entry].placement
    t.member = entry
    t.statement = 0
    if root != 0 then instances t tree Instance { u32 root, u16 entry, VisitType } queued pending
  }
  for index in demanded {
    let site = t.concrete[int index]
    t.member = u32 site.member
    t.statement = site.statement
    instances t tree Instance { u32 site.id, site.member, VisitType } queued pending
    if t.error.len != 0 then return
  }
  let count = if executable.len == 0 then tree.program.len else executable.len
  for i in 0..count {
    let member = if executable.len == 0 then tree.program[i] else executable[i]
    let d = tree.definitions[int member]
    if d.roles & resolve.LIVE == 0 then continue
    let n = tree.nodes[int d.node]
    t.member = member
    t.statement = 0
    if n.kind != parse.Global && n.kind != parse.Persist && n.kind != parse.Type then continue
    if n.kind == parse.Type && n.b != 0 then {
      instances t tree Instance { d.node, u16 member, Declaration } queued pending
      if t.error.len != 0 then return
      continue
    }
    let start = t.items.len
    let k = tree.nodes[int n.a].kind
    let ty = if k == parse.Record || k == parse.Enumeration then types.intern t types.Named d.node 0 else types.read t tree n.a 0
    types.normalize t tree start
    instances t tree Instance { ty, u16 member, VisitType } queued pending
    layout t tree fields values ty
    if t.error.len != 0 then {
      if types.collect t then continue
      return
    }
    let id = t.items[int ty].plain
    if k == parse.Record || k == parse.Enumeration then messages t tree fields values seen queued pending id else {
      if n.kind == parse.Global || n.kind == parse.Persist then {
        t.values[int member].mark = 0
        if values[int id].shape != FIXED || instance.contains t tree ty instance.Mapping then {
          if shrinkable < 64 then shrinkable = shrinkable + 1
          t.values[int member].mark = shrinkable
        }
      }
      if n.kind == parse.Persist then {
        let item = values[int id]
        persistent t tree fields[0..fields.len] values[0..values.len] id item objects schemas
        if t.error.len != 0 && types.collect t then continue
        if item.shape >= SIZED then objects = objects + 1 else if item.flags & SLICE != 0 then q.globals = q.globals + 1
        t.values[int member].placement = u16 schemas.len
      } else if n.kind == parse.Global then {
        if values[int id].shape != FIXED then {
          q.globals = q.globals + 1
          t.values[int member].placement = u16 q.globals
        }
        channels t tree fields values seen id
      }
    }
    if t.error.len != 0 then return
  }
  t.statement = 0
  for i in 0..count {
    let member = if executable.len == 0 then tree.program[i] else executable[i]
    let d = tree.definitions[int member]
    if d.roles & resolve.LIVE == 0 || tree.nodes[int d.node].kind != parse.Function then continue
    let signature = t.values[int member].placement
    if signature != 0 then instances t tree Instance { u32 signature, u16 member, VisitType } queued pending
  }
  var cursor = 0
  while cursor < pending.len && t.error.len == 0 {
    let item = pending[cursor]
    cursor = cursor + 1
    t.member = u32 item.member
    t.statement = item.statement
    layout t tree fields values (u32 item.id)
    if t.error.len == 0 then messages t tree fields values seen queued pending (u32 item.id) else if cyclic t then {
      let _ = types.collect t
    }
  }
}

-- A bound root uses its bare name. Other roots are relative to
-- the entry namespace (including its trailing dot) when possible.
fn key tree ref types.Source, prefix str, member u32 -> str, str = {
  let d = tree.definitions[int member]
  let n = tree.nodes[int d.node]
  if n.b != 0 then return parse.spelling tree.input (int n.b), types.spelling tree n
  let name = tree.input.source[d.name..d.end]
  if instance.belongs name prefix then return "", name[prefix.len..name.len]
  "", name
}

-- The table is at most half full. Report the second declaration
-- in executable order after all shapes and message types are known.
fn keys t ref types.Table, tree ref types.Source, prefix str, roots slice hash.Identity = {
  var slots = buffer u16
  for _ in 0..roots.len {
    push slots 0
    push slots 0
  }
  for root in roots {
    let space, name = key tree prefix root.member
    t.member = root.member
    t.statement = 0
    if name.len > 510 then {
      types.reject t 33 "persistent key exceeds 510 bytes"
      return
    }
    let hash = sha256 name
    var slot = int (load u32 hash 0) % slots.len
    while slots[slot] != 0 {
      let area, other = key tree prefix (u32 slots[slot] - 1)
      if lex.same name other && lex.same space area then {
        t.subject = u32 slots[slot] - 1
        types.reject t 33 "duplicate persistent key"
        return
      }
      slot = (slot + 1) % slots.len
    }
    slots[slot] = u16 (root.member + 1)
  }
}

-- A link ends inline storage. Joining a use to its declaration
-- still needs the layout reached through the wrappers, as in
-- lang/placement.c tracked. A block binds the declared pattern,
-- so its specialized layout can also be new at a read.
-- Reading a linked field yields a reference. A slice
-- must be passed directly, never through that reference.
fn tracked t ref types.Table, ty u32, concrete bool -> u32 = {
  var id = ty
  var indirect = false
  loop {
    id = instance.unnamed t id
    let x = t.items[int id]
    match x.kind {
      types.Ref => {
        if !indirect && (instance.outer t x.a).kind == types.Slice then return id
        indirect = true
      }
      types.Link | types.View => indirect = true
      types.Optional | types.Slice => { }
      _ => return if concrete || indirect then id else 0
    }
    id = x.a
  }
}

-- Layout can be cached by a declaration before a mapping
-- reaches it. Only a previous mapping cuts off this walk.
-- Plain elements have edges only to array elements and
-- record fields, already in declaration order.
const MAPPED byte = 16

fn mark_mapped t ref types.Table, fields slice u32, values view Value, root u32 = {
  if values[int root].state & MAPPED != 0 then return
  var path = arr 65 u32
  var next = arr 65 u32
  var depth = 1
  path[0] = root
  values[int root].state = values[int root].state | MAPPED
  while depth != 0 {
    let slot = depth - 1
    let ty = t.items[int path[slot]]
    if next[slot] == ty.count then {
      depth = slot
      continue
    }
    let child = fields[int (ty.first + next[slot])]
    next[slot] = next[slot] + 1
    if values[int child].state & MAPPED != 0 then continue
    if depth == path.len then {
      types.reject t 4 "mapped types nest deeper than 64"
      return
    }
    values[int child].state = values[int child].state | MAPPED
    path[depth] = child
    next[depth] = 0
    depth = depth + 1
  }
}

-- Only resizable roots and mapping owners propagate a shrink.
fn global_bit t ref types.Table, definition u32 -> u64 = {
  if definition == 0 then return 0
  let bit = t.values[int definition - 1].mark
  if bit == 0 then 0 else u64 1 << u64 (bit - 1)
}

-- The first root a callee shrinks, which a message about the call names.
-- Only a live root has a bit number in its mark.
fn first_shrunk t ref types.Table, tree ref types.Source, mask u64 -> u32 = {
  var first = u32 0
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let kind = tree.nodes[int d.node].kind
    if d.roles & resolve.LIVE == 0 || kind != parse.Global && kind != parse.Persist then continue
    if mask & global_bit t (u32 i + 1) != 0 && (first == 0 || t.values[i].mark < t.values[int first - 1].mark) then first = u32 i + 1
  }
  first
}

-- The oldest reference into a root that shrinks, of the first such root.
fn global_overlap t ref types.Table, mask u64, definition u32, head u32, own u32, receiver u16 -> u32 = {
  var id = head
  var found = u32 0
  var first = byte 0
  while id != 0 {
    let item = t.loans[int id - 1]
    let same = definition != 0 && item.definition == definition || item.shrinking && mask & global_bit t item.definition != 0
    if same && !item.conflict && id != own && (receiver == 0 || receiver != item.receiver) then {
      let mark = t.values[int item.definition - 1].mark
      if found == 0 || mark <= first then {
        found = id
        first = mark
      }
    }
    id = item.live
  }
  found
}

fn overlaps t ref types.Table, check instance.Loan, head u32, whole bool -> u32 = {
  var id = head
  var earliest = u32 0
  while id != 0 {
    let item = t.loans[int id - 1]
    if item.receiver != 0 && item.receiver <= check.shrink then {
      id = item.live
      continue
    }
    if item.first_closed != 0 && item.first_closed <= check.shrink then break
    if item.wide && item.alternatives != 0 then {
      id = item.alternatives
      continue
    }
    let same_field = whole && !item.handle && (check.operation == 0 || item.token != check.operation) || item.field == 0 || item.wide || check.affected & (1 | u64 1 << u64 item.field) != 0
    if same_field && id != check.source && item.receiver != check.receiver then {
      if item.holds_root then earliest = id else if check.through_parameter then {
        if item.sources & u32 1 << u32 (check.shrink - 1) != 0 || item.wide then earliest = id
      } else if item.local == check.shrink || item.wide && item.last_local > check.outer_count then earliest = id
    }
    id = item.live
  }
  earliest
}

-- What encloses a block being placed: its stacks have their own numbers,
-- and a temporary it holds to its end is none of the outer statement's.
type Outside = rec
  site int,
  used u64,
  peak int,
  held int

-- An initializer joins its global before entering statement one.
-- Only a temporary stack already lasts through the statement.
-- A named stack cannot be held for an indirect borrow.
-- An optional reference may be absent after filtering
-- the inputs of a call. Clearing a link needs no root.
-- Save the enclosing stack mask on the boundary itself.
-- A coroutine outlives what its caller holds. It borrows
-- only from what never ends.
fn uses t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, seen ref buffer 256 u32, member u32, first u32, peak ref int = {
  var used = if copy peak == input.STACKS then u64 0xffffffffffffffff else (u64 1 << u64 (copy peak)) - 1
  var slots = arr input.STACKS u64
  var depth = 0
  var pending = buffer u64
  var held = 0
  var outside = arr 64 Outside
  var nested = 0
  for i in int first - 1..t.uses.len {
    let site = t.uses[i]
    t.statement = site.statement
    if site.statement == 0 then t.member = types.NO_MEMBER else t.member = member
    let id = t.items[int site.ty].plain
    match site.kind {
      instance.Suspension => { }
      instance.EnterBlock => {
        outside[nested] = Outside { i, used, copy peak, held }
        nested = nested + 1
        used = 0
        peak = 0
      }
      instance.LeaveBlock => {
        if nested != 0 then {
          nested = nested - 1
          let outer = outside[nested]
          t.uses[outer.site].stacks = u64 (copy peak)
          for j in outer.held..held { pending[j] = 0 }
          used = outer.used
          peak = outer.peak
        }
      }
      instance.Inplace => types.detail t 13 "unbound temporary handle" 0 0 (u32 site.ty)
      instance.Layout => layout t tree fields values id
      instance.BindingStack | instance.ReleaseStack | instance.HoldStack | instance.CopyStack => {
        layout t tree fields values id
        if t.error.len != 0 && !(cyclic t && types.collect t) then return
        let item = values[int id]
        let copied = site.kind == instance.CopyStack
        let count = if copied && site.token != 0 then 0 else if item.shape == FIXED then int item.parts else 1
        var mask = u64 0
        for _ in 0..count {
          if site.kind == instance.BindingStack || copied then {
            if used == u64 0xffffffffffffffff then {
              types.reject t 26 "more than 64 data stacks live at once"
              return
            }
            var bit = u64 1
            var limit = 1
            while used & bit != 0 {
              bit = bit << 1
              limit = limit + 1
            }
            used = used | bit
            t.uses[i].stacks = t.uses[i].stacks | bit
            if copied then mask = mask | bit else {
              slots[depth] = bit
              depth = depth + 1
            }
            if limit > copy peak then peak = limit
          } else {
            depth = depth - 1
            mask = mask | slots[depth]
          }
        }
        if site.kind == instance.HoldStack || copied then {
          var keep = true
          if !copied && site.statement != 0 then {
            let choice = t.loans[int site.statement - 1]
            let single = choice.source != 0 && t.loans[int choice.source - 1].single_place
            keep = choice.local == choice.receiver || !single && choice.wide && choice.last_local >= choice.first_closed
          }
          held = instance.save pending held (if keep then mask else u64 0)
          if !keep then used = used ^ mask
        } else used = used ^ mask
      }
      instance.NextArm | instance.JoinArms | instance.EndStatement => {
        let mark = held - int site.statement
        var mask = u64 0
        for j in mark..held { mask = mask | pending[j] }
        if site.kind == instance.JoinArms then used = used | mask else used = used ^ used & mask
        held = if site.kind == instance.EndStatement then mark else instance.save pending mark mask
      }
      instance.LoanCheck => {
        let loan = t.loans[int site.statement - 1]
        t.statement = loan.statement
        if loan.arm_join then {
          let join = t.loans[int loan.source - 1]
          if loan.unrooted then {
            if join.shrinking then types.detail t 21 "a shrinkable global needs a single root" (joined_name t tree join) 0 1
          } else if join.clash then {
            let arm = t.loans[int join.source - 1]
            let prior = t.loans[int join.prior - 1]
            let global_last = arm.shrinking && !prior.shrinking
            types.detail t 21 "a shrinkable global needs a single root" (joined_name t tree (if global_last then arm else prior)) (joined_name t tree (if global_last then prior else arm)) 1
          }
        } else if loan.to_coroutine then {
          if loan.local != 0 || loan.sources != 0 || loan.last_temp != 0 || loan.shrinking then types.detail t 21 "borrowed coroutine argument" (if loan.local == instance.PARTIAL then 0 else loan.root_name) 0 0
        } else if loan.link_join then {
          if loan.wide || loan.retarget != 0 && !same_root t.loans[int loan.retarget - 1] loan then types.detail t 23 "links into two roots" 0 0 0
        } else if loan.handle_event then holds.check t tree loan else if loan.checked_place != 0 then {
          if loan.invalidated then {
            let source = t.loans[int loan.source - 1]
            if source.block_result != 0 then types.detail t 22 "block may shrink" loan.checked_place source.block_result 0 else if source.far || loan.root_name != 0 then types.detail t 22 "shrink read out" loan.checked_place (if loan.root_name != 0 then loan.root_name else if source.temporary_base then 0 else source.root_name) 0 else if source.wide then types.detail t 22 "shrink ambiguous" loan.checked_place 0 0
          }
        } else if loan.operation != 0 && loan.retarget != 0 then {
          let target = t.loans[int loan.retarget - 1]
          if !loan.shrinking && loan.definition == 0 && (target.definition != 0 || target.callback || target.far || target.wide || target.sources != 0 || target.block_result != 0 || loan.last_local > target.local && target.local != 0 && loan.last_local != instance.PARTIAL && loan.rank > target.rank) && loan.root_name != 0 then types.detail t 21 "escape to place" loan.root_name loan.operation 0
        } else if loan.conflict && loan.told then { } else if loan.conflict then types.detail t 21 "a shrinkable global needs a single root" loan.root_name loan.other_name 0 else if loan.mapping_owner != 0 then {
          if loan.wide || loan.local != loan.mapping_owner then types.detail t 21 "mapped view requires its owning handle" (if loan.wide then 0 else loan.root_name) loan.token loan.caller_name
        } else if loan.link_store && loan.stored then {
          if loan.root_name != 0 then {
            let same = loan.retarget != 0 && t.loans[int loan.retarget - 1].root_name == loan.root_name
            if !same || loan.holds_root && loan.definition != 0 then types.detail t 23 "constructed link" loan.token loan.root_name (if same then 6 else loan.caller_name)
          }
        } else if loan.stored then {
          if loan.shrinking then types.detail t 21 (if loan.joining && types.recovering t then "stored call result" else "stored borrow of a shrinkable global") loan.definition loan.token loan.caller_name
        } else if loan.shrink != 0 then {
          let shared = loan.shrink == instance.STATIC
          let in_block = shared && loan.callback && global_bit t loan.definition != 0
          let place = if named tree site.ordinal then site.ordinal else 0
          if !shared && loan.invalidated then types.detail t 22 "shrink read out" site.token 0 0
          var live = if shared then loan.live else overlaps t loan loan.live false
          if live != 0 && (!shared || loan.invalidated) && t.loans[int live - 1].token == 0 && t.loans[int live - 1].by_address then {
            if place != 0 then types.detail t 22 "shrink under held place" place 0 0 else types.detail t 22 "shrink under held reference" site.token 0 0
            live = 0
          }
          let held_id = if shared then loan.held else overlaps t loan loan.held true
          if if shared then loan.invalidated else live != 0 || held_id != 0 then {
            var token = if site.token == 0 then loan.root_name else site.token
            if shared then {
              let conflict = if live != 0 then live else held_id
              let def = if conflict == 0 || in_block then loan.definition else t.loans[int conflict - 1].definition
              if def != 0 && (site.token == 0 || in_block) then token = tree.nodes[int tree.definitions[int def - 1].node].token
            }
            if live == 0 && held_id != 0 && t.loans[int held_id - 1].by_address && (t.loans[int held_id - 1].wide || t.loans[int held_id - 1].far) && !(t.loans[int held_id - 1].first_closed == 0 && t.loans[int held_id - 1].local == loan.shrink) then types.detail t 22 "shrink ambiguous hold" token 0 0 else if in_block && live == 0 && held_id == 0 then types.detail t 22 "shrink in block" token 0 0 else if live == 0 && place != 0 then types.detail t 22 "shrink under held place" place 0 0 else if in_block then types.detail t 22 "shrink in block" token 0 0 else if live != 0 && place != 0 then types.detail t 22 "shrink through place" place 0 t.loans[int live - 1].token else if live == 0 then {
              if held_id != 0 && loan.operation != 0 && t.loans[int held_id - 1].token == loan.operation then types.detail t 22 "shrink under argument" token loan.caller_name (u32 t.loans[int held_id - 1].argument + 1) else types.detail t 22 "shrink under held reference" token 0 0
            } else types.detail t 22 "shrink under live reference" token loan.caller_name t.loans[int live - 1].token
          }
        } else if loan.first_closed != 0 then {
          let last = closed_last loan
          let deeper = loan.limit != 0 && loan.local != 0 && loan.local != instance.PARTIAL && loan.rank >= loan.limit
          if last < loan.first_closed && loan.last_temp <= loan.before_scope && !deeper && !(loan.unheld && loan.scope_end) then { } else if loan.operation == 0 && loan.limit != 0 then {
            types.detail t 21 "block return escapes" loan.root_name 0 0
          } else if loan.operation != 0 then types.detail t 21 "escape to place" (if deeper then loan.root_name else 0) loan.operation 0 else types.detail t 21 "reference outlives its block" (if !loan.scope_end then 0 else loan.root_name) loan.token (if !loan.scope_end then 0 else if loan.end_of != 0 then u32 loan.end_of else 1)
        } else if loan.retarget != 0 then {
          let original = t.loans[int loan.retarget - 1]
          let local = loan.local != 0 || loan.sources != 0
          let absent = !local && !loan.static_data && loan.definition == 0 && !loan.wide
          let nothing = absent && !loan.far && loan.last_temp == 0
          if loan.link_store && loan.wide && types.recovering t then types.detail t 23 "ambiguous link" loan.token loan.caller_name 0 else if loan.link_store && local && (original.wide || original.far) then {
            types.reject t 21 "link destination may reach another root"
          } else if loan.wide || !loan.link_store && loan.far && !original.far || loan.sources != original.sources || loan.local != original.local || loan.last_temp != original.last_temp || loan.definition != original.definition || loan.static_data != original.static_data then {
            if !loan.link_store then types.detail t 21 (if loan.static_data && !local && !loan.wide then "static data changes root" else if nothing then "no reference changes root" else "reference changes root") loan.root_name loan.token loan.definition else if !absent then types.detail t 23 "link points outside its storage" loan.token loan.root_name original.root_name
          }
        } else if !loan.joining && loan.local != 0 then types.detail t 21 "reference outlives its storage" loan.root_name 0 0
      }
      instance.EscapingResult => types.detail t 21 "reference outlives its storage" site.token site.ordinal 0
      instance.ReadLink => types.detail t 23 "link read from a copy" site.token 0 0
      instance.ExplicitCopy | instance.GlobalMove => {
        layout t tree fields values id
        if t.error.len != 0 then return
        if values[int id].flags & HANDLE != 0 then types.detail t 27 (if site.kind == instance.GlobalMove then "cannot move a handle out of a global" else "copy holds a handle") site.token 0 0
      }
      instance.BoundCopy | instance.PartCopy => {
        layout t tree fields values id
        if t.error.len != 0 then return
        let item = values[int id]
        var header = t.items[int id]
        while header.kind == types.Optional { header = t.items[int header.a] }
        let indirect = header.kind == types.Tuple && item.flags & ADDRESS != 0
        if item.flags & LINK != 0 || site.kind == instance.PartCopy && (indirect || item.state & NESTED_LINKS != 0) then types.detail t 23 "copy holds links" site.token site.ordinal id
      }
      instance.Mapped => {
        layout t tree fields values id
        if t.error.len != 0 then return
        let ty = t.items[int id]
        let element = if ty.kind == types.Slice then ty.a else id
        if values[int element].flags & NONPLAIN != 0 then {
          t.actual = element
          types.reject t 25 "map requires plain elements"
          let _ = types.collect t
        } else mark_mapped t fields[0..fields.len] values[0..values.len] element
      }
      instance.Message => check_message t tree fields values seen id
      instance.Encoded | instance.Stored | instance.Spawned => {
        check_message t tree fields values seen id
        if t.error.len == 0 then {
          let item = values[int id]
          if site.kind == instance.Spawned then {
            if item.shape != FIXED then types.detail t 26 "a cell's first message is fixed-size" 0 0 id
          } else if item.flags & HANDLE != 0 then types.detail t 25 "bytes cannot carry a handle" 0 0 id else if site.kind == instance.Stored && item.shape != FIXED then {
            t.actual = id
            types.reject t 26 "store needs a fixed-size value"
          }
        }
      }
    }
    if t.error.len != 0 && !types.collect t then return
    if site.last then return
  }
}

-- Past its scope a binding is what the statement holds of it, a temporary.
fn name_after item instance.Loan -> u32 = if item.scope_end && item.local == instance.PARTIAL then u32 0 else item.root_name

-- What is in a global that can shrink is named by the global, also where a
-- call gave it.
fn joined_name t ref types.Table, tree ref types.Source, item instance.Loan -> u32 = {
  if !item.shrinking || item.definition == 0 then return name_after item
  tree.nodes[int tree.definitions[int item.definition - 1].node].token
}

-- The last slot a value leaves its scope with. What it reaches on a data
-- stack is held for the statement, but the fields of a record are copied.
fn closed_last item instance.Loan -> u16 = if item.scope_end && (!item.far && !item.of_record || item.local == instance.PARTIAL) then item.last_fixed else item.last_local

fn same_root a instance.Loan, b instance.Loan -> bool = a.local == b.local && a.sources == b.sources && a.definition == b.definition && a.static_data == b.static_data

-- Whether a place starts from a name. Any other is reported by the
-- name of its root (lang/roots.c shrunk_text).
fn named tree ref types.Source, place u32 -> bool = {
  var base = tree.nodes[int place]
  while base.kind == parse.Field || base.kind == parse.Index || base.kind == parse.Prefix {
    base = tree.nodes[int base.a]
  }
  base.kind == parse.Name
}

-- A reference to all of its root keeps the field the trim named, or
-- the callee's fields.
fn whole_place item ref instance.Loan, root instance.Loan, part byte = {
  if item.whole_of == 0 || item.whole_of != item.shrink || root.field != 0 then return
  item.field = part
  item.wide = false
}

-- A trim through a returned reference has its root only now. A
-- global has its own check. Without a single root, refuse the trim
-- if another reference is live. A callee's trim counts for the field
-- the reference is in. Without one, the callee's fields may be those
-- of a nested record, so its trim counts for the whole root. A
-- reference to several roots or read out of a record is never
-- trimmed. The frontend reports it where the trim is (uses). The
-- result of several arguments is named by the first.
fn late_root q ref instance.Queue, t ref types.Table, effects ref buffer u64, item ref instance.Loan = {
  let root = t.loans[int item.shrink_root - 1]
  var first = item.shrink_root
  while t.loans[int first - 1].prior != 0 { first = t.loans[int first - 1].prior }
  while t.loans[int first - 1].root_name == 0 && t.loans[int first - 1].source != 0 {
    first = t.loans[int first - 1].source
  }
  item.shrink_root = 0
  item.root_name = if root.root_name != 0 then root.root_name else t.loans[int first - 1].root_name
  let part = item.field
  item.field = root.field
  item.wide = item.when_called != 0 && root.field == 0
  if !root.wide && !root.far && root.local != 0 && root.local != instance.PARTIAL && root.sources == 0 then {
    item.shrink = root.local
    item.outer_count = root.local - 1
    whole_place item root part
    return
  }
  if !root.wide && !root.far && root.local == 0 && root.sources != 0 && root.sources & root.sources - 1 == 0 then {
    var slot = u16 1
    while root.sources != u32 1 << u32 (slot - 1) { slot = slot + 1 }
    item.shrink = slot
    item.through_parameter = true
    whole_place item root part
    return
  }
  var trimmed = true
  if item.when_called != 0 then {
    let start = q.functions[int item.when_called - 1].shrinks
    trimmed = start != 0 && effects[int start - 1 + int item.argument] != 0
    if !trimmed then item.live = 0
  }
  if trimmed && (root.wide || root.far) && !types.recovering t then q.unchecked_trim = true
  while !root.wide && !root.far && root.definition == 0 && !root.static_data && item.live != 0 {
    let live = t.loans[int item.live - 1]
    if live.receiver == 0 || live.receiver != item.receiver then q.unchecked_trim = true
    item.live = live.live
  }
  item.shrink = instance.STATIC
  item.when_called = 0
  item.live = 0
  item.held = 0
}

-- Each source precedes the use that depends on it. Only an
-- argument that can reach the result contributes to its lifetime.
-- A single result with distinct possible roots is wide.
-- It can borrow any reference parameter. Separate returns
-- contribute their individual masks without widening.
-- At a call, distinct actual arguments can include a literal.
-- Direct joins with a read-only literal keep their other root.
-- Global storage is a distinct root even for a read-only
-- slice. Equal lifetimes keep the first root in source order.
-- Even a wide function can receive only absent options.
-- Keep the first parameter at a join for retarget checks.
-- A legal assignment keeps the binding's original root.
-- Finish a call after its last argument. A later assignment
-- may use that result on either side of a join. Neither a
-- partial argument list nor that later join is the call.
-- A wide static return affects the forwarded result.
-- Shrinks propagate in the same callee-first order. Each bit
-- names a whole reference parameter. Without that effect a
-- conditional shrink check has no root to compare.
-- Only a wide parameter return borrows every argument.
-- Retargeting needs the chosen root. A binding must also
-- outlive every other local that contributed to the join.
-- Initializers also call functions but have no callers of their own.
-- Allocate one summary word per parameter only for functions
-- that shrink through a parameter. Bit zero denotes the whole
-- binding, bits 1 through 63 denote top-level record fields.
-- A shrinkable root takes precedence. Among fixed roots,
-- keep the first persistent one until a global replaces it.
-- Trimming an inline root checks live references in this
-- function. Only a resizable root propagates a bit.
-- Distinct return statements join the same way as expression arms.
-- Whether a trim goes through a reference that was read out of a
-- record is known only here. The frontend reports it at the
-- argument (checked_place).
-- An arm that names a reference to parameters reaches no local.
-- The other root goes on, which ends first, or the first of two globals.
fn results q ref instance.Queue, t ref types.Table, tree ref types.Source, f instance.Body, index int, effects ref buffer u64 = {
  for i in int f.first_loan..int f.end_loan {
    var item = t.loans[i]
    if item.checked_place != 0 then {
      if item.when_called == 0 then t.loans[i].invalidated = true else {
        let start = q.functions[int item.when_called - 1].shrinks
        if start != 0 && effects[int start - 1 + int item.argument] != 0 then t.loans[i].invalidated = true
      }
      continue
    }
    if item.shrink == instance.PARTIAL then {
      late_root q t effects item
      t.loans[i] = item
    }
    if item.shrink == instance.STATIC then {
      let definition = if item.shrink_root == 0 then u32 0 else t.loans[int item.shrink_root - 1].definition
      if item.global_only then {
        let root = t.loans[int item.shrink_root - 1]
        if root.wide || root.far then t.loans[i].invalidated = item.receiver == 0 else if definition == 0 && item.receiver == 0 then q.unchecked_trim = true
      }
      var mask = global_bit t definition
      if item.when_called != 0 then {
        let callee = q.functions[int item.when_called - 1]
        if item.shrink_root == 0 then mask = callee.global_shrinks else if callee.shrinks == 0 || effects[int callee.shrinks - 1 + int item.argument] == 0 then continue
      }
      if mask != 0 || definition != 0 then {
        if index >= 0 then q.functions[index].global_shrinks = q.functions[index].global_shrinks | mask
        let live = global_overlap t mask definition item.live 0 item.receiver
        let held = if mask == 0 then u32 0 else global_overlap t mask definition item.held item.source 0
        t.loans[i].invalidated = t.loans[i].invalidated || item.callback && mask != 0 || live != 0 || held != 0
        t.loans[i].live = live
        t.loans[i].held = held
        t.loans[i].definition = if item.callback && item.shrink_root == 0 then first_shrunk t tree mask else definition
        if item.when_called != 0 && item.shrink_root == 0 then t.loans[i].caller_name = q.functions[int item.when_called - 1].member + 1
      }
      continue
    }
    if item.shrink != 0 then {
      var mask = u64 1 << u64 item.field
      if item.when_called != 0 then {
        let start = q.functions[int item.when_called - 1].shrinks
        let effect = if start == 0 then u64 0 else effects[int start - 1 + int item.argument]
        if item.field == 0 || effect == 0 then mask = effect
      }
      if mask != 0 && item.wide then mask = 1
      let through = if item.shrink_root == 0 then instance.Loan { } else t.loans[int item.shrink_root - 1]
      if mask != 0 && (through.far || through.wide) then {
        t.loans[i].invalidated = !types.recovering t
        mask = 0
      }
      t.loans[i].affected = mask
      if mask == 0 then {
        t.loans[i].live = 0
        t.loans[i].held = 0
      } else if item.through_parameter && index >= 0 then {
        let fnc = ref q.functions[index]
        if fnc.shrinks == 0 then {
          let count = int (types.count t t.items[int fnc.signature].a)
          if effects.len + count > 16384 then {
            types.reject t 4 "more than 16384 parameters of functions that shrink"
            return
          }
          fnc.shrinks = u32 effects.len + 1
          for _ in 0..count { push effects 0 }
        }
        let offset = int fnc.shrinks - 1 + int item.shrink - 1
        effects[offset] = effects[offset] | mask
      }
      continue
    }
    if item.callee != 0 then {
      let callee = q.functions[int item.callee - 1]
      if callee.sources & u32 1 << u32 item.argument == 0 then {
        item.local = 0
        item.last_fixed = 0
        item.last_temp = 0
        item.static_data = false
        item.root_name = 0
        item.source = 0
      }
    }
    if item.source != 0 && t.loans[int item.source - 1].escaped then item.source = 0
    if item.prior != 0 && t.loans[int item.prior - 1].escaped then item.prior = 0
    item.last_local = if item.last_temp == 0 then item.local else u16 0
    if item.source != 0 then {
      let source = t.loans[int item.source - 1]
      if source.local != 0 then {
        item.local = source.local
        item.root_name = name_after source
        item.last_local = source.last_local
        item.last_fixed = source.last_fixed
        item.last_temp = source.last_temp
        if item.scope_end && !item.of_record && source.last_local >= item.first_closed && source.last_fixed < item.first_closed && !source.far then {
          item.local = instance.PARTIAL
          item.last_local = instance.PARTIAL
        } else item.rank = source.rank
      }
      if name_after source != 0 then item.root_name = source.root_name
      item.temporary_base = item.temporary_base || source.temporary_base
      item.unheld = item.unheld || source.unheld
      if source.block_result != 0 then item.block_result = source.block_result
      item.far = item.far || source.far
      item.sources = source.sources
      if item.field == 0 && !item.far && !item.whole then item.field = source.field
      item.definition = source.definition
      item.shrinking = source.shrinking
      item.conflict = source.conflict
      item.told = item.told || source.told && source.conflict
      item.other_name = source.other_name
      item.static_data = item.static_data || source.static_data
      item.wide = item.wide || source.wide
    }
    if item.through_parameter && item.source != 0 && item.sources != 0 && t.loans[int item.source - 1].local == 0 then item.last_local = 0
    if item.prior != 0 then {
      let prior = t.loans[int item.prior - 1]
      item.told = item.told || prior.told && prior.conflict
      item.clash = prior.shrinking && (if item.shrinking then prior.definition != item.definition else item.local != 0 || item.sources != 0) || item.shrinking && !prior.shrinking && (prior.local != 0 || prior.sources != 0)
      if item.told && item.clash then {
        item.conflict = true
        if item.shrinking then {
          item.definition = prior.definition
          item.shrinking = prior.shrinking
          item.root_name = prior.root_name
          item.local = prior.local
          item.sources = prior.sources
          item.rank = prior.rank
        }
      } else if prior.shrinking && (item.shrinking && prior.definition != item.definition || item.local != 0 || item.sources != 0) then {
        item.other_name = joined_name t tree item
        item.root_name = joined_name t tree prior
      } else if item.shrinking && (prior.local != 0 || prior.sources != 0) then {
        item.root_name = joined_name t tree item
        item.other_name = prior.root_name
      }
      let rooted = prior.local != 0 || prior.sources != 0
      if rooted && item.local == 0 && item.sources == 0 then item.field = prior.field else if rooted && prior.field != item.field then item.field = 0
      if prior.last_temp > item.last_temp then item.last_temp = prior.last_temp
      if prior.last_fixed > item.last_fixed then item.last_fixed = prior.last_fixed
      if prior.last_local > item.last_local then item.last_local = prior.last_local
      if prior.local != 0 then {
        if item.local != 0 && item.local != prior.local then item.wide = true
        if item.local == 0 || prior.rank >= item.rank then {
          item.local = prior.local
          if !item.shrinking then item.root_name = prior.root_name
          item.rank = prior.rank
        }
      }
      item.far = item.far || prior.far
      if prior.definition != 0 || prior.static_data then {
        if prior.definition != item.definition && (item.definition != 0 || item.static_data) then {
          if item.callee != 0 || item.writable || !prior.static_data && !item.static_data then item.wide = true
        }
        if prior.shrinking && item.shrinking && prior.definition != item.definition then item.conflict = true
        if !item.shrinking then {
          item.static_data = prior.static_data
          item.definition = prior.definition
          item.shrinking = prior.shrinking
          if item.local == 0 && item.sources == 0 && prior.root_name != 0 then item.root_name = prior.root_name
        }
      }
      item.conflict = item.conflict || prior.conflict
      item.wide = item.wide || prior.wide
      if prior.sources != 0 then {
        if item.sources != 0 && item.sources != prior.sources then item.wide = true
        item.sources = prior.sources
        if item.local == 0 && !item.shrinking && prior.root_name != 0 then item.root_name = prior.root_name
      }
    }
    if !item.static_data && item.definition == 0 && item.local == 0 && item.sources == 0 then item.wide = false
    if item.local != 0 && item.sources != 0 && !item.through_parameter then item.wide = true
    if (item.static_data || item.definition != 0) && (item.sources != 0 || item.local != 0) then {
      if item.callee != 0 || item.writable || item.definition != 0 then item.wide = true
      if item.shrinking then item.conflict = true
      item.definition = 0
      item.static_data = false
      if item.told && item.clash then item.shrinking = false
    }
    if item.complete then {
      let callee = q.functions[int item.callee - 1]
      item.far = item.far || callee.far
      let actual = item.local != 0 || item.sources != 0 || item.static_data || item.definition != 0
      var roots = if actual then 1 else 0
      if callee.wide then roots = roots + 1
      if callee.definition != 0 then roots = roots + 1
      if callee.static_data && item.writable then roots = roots + 1
      if roots > 1 then item.wide = true
      if !actual then {
        item.definition = callee.definition
        item.shrinking = callee.shrinking
        item.static_data = item.definition == 0 && callee.static_data
      }
    }
    if index >= 0 && item.statement != 0 && item.operation == 0 && !item.joining && !item.stored && item.retarget == 0 && item.first_closed == 0 && item.shrink == 0 then {
      let mask = item.sources
      if item.static_data then q.functions[index].static_data = true
      let prior = q.functions[index]
      if item.shrinking && (prior.sources != 0 || prior.shrinking && prior.definition != item.definition) || prior.shrinking && mask != 0 then item.conflict = true
      if item.conflict && prior.definition != 0 then {
        let name = tree.nodes[int tree.definitions[int prior.definition - 1].node].token
        if item.shrinking then item.other_name = name else {
          item.other_name = item.root_name
          item.root_name = name
        }
      }
      if item.definition != 0 then {
        let decl = tree.nodes[int tree.definitions[int item.definition - 1].node]
        if item.shrinking || !prior.shrinking && (prior.definition == 0 || decl.kind == parse.Global) then {
          q.functions[index].definition = item.definition
          q.functions[index].shrinking = item.shrinking
        }
      }
      if prior.definition != 0 && item.definition != 0 && prior.definition != item.definition then q.functions[index].wide = true
      if item.wide then q.functions[index].wide = true
      if item.far then q.functions[index].far = true
      let inputs = if item.wide && mask != 0 then u32 0xffffffff else mask
      q.functions[index].sources = q.functions[index].sources | inputs
    }
    if item.scope_end && item.operation == 0 then item.escaped = item.unheld || closed_last item >= item.first_closed || item.last_temp > item.before_scope
    t.loans[i] = item
  }
}

-- Place the concrete signature of each executable instance in
-- callee order. A channel shares its message slot with fields
-- and globals that carry the same erased type. Implicit printer
-- parameters can stay symbolic and have no storage of their own.
fn parameters q ref instance.Queue, t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer Value, seen ref buffer 256 u32, order slice u16, bodies slice instance.Body, effects ref buffer u64 = {
  for index in order {
    let f = q.functions[int index]
    t.function = u32 index + 1
    t.member = f.member
    t.statement = 0
    let signature = t.items[int t.items[int f.signature].plain]
    let copies = instance.copies_parameters q f
    var peak = 0
    var param = signature.a
    while param != 0 {
      let item = t.items[int param]
      layout t tree fields values item.a
      if t.error.len == 0 then channels t tree fields values seen item.a
      if t.error.len != 0 then {
        if !types.collect t then return
        param = item.b
        continue
      }
      if copies && values[int item.a].shape != FIXED && !instance.borrows t item.a then peak = peak + 1
      param = item.b
    }
    if index == 0 then q.entry_stacks = peak
    let body = bodies[int f.body - 1]
    results q t tree body (int index) effects
    if body.first_use != 0 then uses t tree fields values seen f.member body.first_use peak
    q.functions[int index].first_use = body.first_use
    q.functions[int index].stacks = peak
    if t.error.len != 0 && !types.collect t then return
  }
  t.function = 0
}

-- Values take their data stacks as the program runs. Only the globals,
-- which hold theirs from the start, are counted for the whole program.
fn finish q ref instance.Queue, t ref types.Table, graph slice instance.Vertex = {
  for i in 0..q.functions.len {
    q.functions[i].suspends = graph[int q.functions[i].vertex - 1].effects & instance.SUSPENDS != 0
  }
  if q.globals > input.STACKS then {
    t.member = types.NO_MEMBER
    t.statement = 0
    t.subject = u32 q.globals
    types.reject t 26 "more than 64 globals on stacks"
  }
}
