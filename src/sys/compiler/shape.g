-- Persistent values use the stored representation in lib/schema.h.
-- Field and variant names survive. Declaration names do not.
type Writer = rec
  bytes buffer 4096 byte,
  failed bool,
  invalid bool,
  message bool,
  checks int

fn put w ref Writer, value byte = {
  if w.bytes.len == 4096 then w.failed = true else push w.bytes value
}

fn short w ref Writer, value u32 = {
  if value > 65535 then w.failed = true
  put w (byte (value & 255))
  put w (byte (value >> 8 & 255))
}

fn word w ref Writer, value u32 = {
  short w (value & 65535)
  short w (value >> 16)
}

fn name w ref Writer, text str = {
  if text.len == 0 || text.len > 255 then {
    w.failed = true
    return
  }
  put w (byte text.len)
  for c in text { put w c }
}

fn code kind types.Kind -> byte = match kind {
  types.Int => 1
  types.Byte => 2
  types.Float => 3
  types.Bool => 4
  types.I8 => 5
  types.I16 => 6
  types.I32 => 7
  types.U16 => 8
  types.U32 => 9
  types.U64 => 10
  types.F32 => 11
  types.Prog => 12
  types.Fixed => 18
  types.Bound => 19
  types.Array => 20
  types.Buffer => 21
  types.Optional => 22
  types.Link => 23
  types.Packed => 24
  types.Slice => 25
  types.Object => 28
  _ => 0
}

-- The stored prefix differs from the inline value. An array
-- contributes its eight-byte header even when its tail is variable.
-- Compute the reader's extent while closing each writer frame.
type Frame = rec
  base int,
  id u32,
  variant u32,
  field u32,
  wrapper u32,
  tag byte,
  variants byte,
  row placement.Value,
  payload placement.Value

fn extent w ref Writer, bytes int -> u32 = {
  if bytes > 0xffffffff then {
    w.invalid = true
    return 0
  }
  u32 bytes
}

fn wrap w ref Writer, t ref types.Table, id u32, child placement.Value -> placement.Value = {
  let ty = t.items[int id]
  var out = child
  match ty.kind {
    types.Link => return placement.Value { size = 4, alignment = 4, flags = placement.LINK }
    types.Object => {
      if child.flags & placement.SLICE != 0 then w.invalid = true
      return placement.Value { size = 16, alignment = 8, flags = placement.OBJECT }
    }
    types.Optional => {
      if t.items[int ty.a].kind != types.Link then out.size = extent w (int child.size + int child.alignment)
    }
    types.Packed => out.shape = placement.SIZED
    types.Fixed | types.Bound | types.Array | types.Buffer | types.Slice => {
      if child.shape != placement.FIXED || child.size == 0 then w.invalid = true
      if ty.kind == types.Slice then {
        if child.flags != 0 then w.invalid = true
        return placement.Value { size = 16, alignment = 8, flags = placement.SLICE }
      }
      if ty.kind == types.Array || ty.kind == types.Buffer then {
        out.size = 8
        out.alignment = 8
        out.shape = placement.SIZED
      } else {
        out.size = extent w (placement.array_bytes ty child.size)
        if ty.kind == types.Bound then out.alignment = 8
      }
    }
    _ => w.invalid = true
  }
  out
}

fn append w ref Writer, row ref placement.Value, item placement.Value = {
  if row.shape != placement.FIXED then w.invalid = true
  row.size = extent w (placement.aligned (int row.size) item.alignment + int item.size)
  if item.alignment > row.alignment then row.alignment = item.alignment
  row.flags = row.flags | item.flags
  row.shape = item.shape
}

-- Each variant contributes one aligned row to the payload union.
fn close_row w ref Writer, f ref Frame = {
  let row = f.row
  let bytes = extent w (placement.aligned (int row.size) row.alignment)
  if bytes > f.payload.size then f.payload.size = bytes
  if row.alignment > f.payload.alignment then f.payload.alignment = row.alignment
  f.payload.flags = f.payload.flags | row.flags
  if row.shape != placement.FIXED then f.payload.shape = row.shape
  f.row = placement.Value { }
}

-- A byte enum in a transient message has a one-byte representation
-- and an explicit set of allowed tags. Each check precedes the
-- ordinary schema, in field order, and uses an absolute byte offset.
fn byte_tags w ref Writer, s ref types.Source, body parse.Node, offset int = {
  if offset >= 4000 || w.bytes.len > 4096 - 35 then {
    w.failed = true
    return
  }
  let start = w.checks
  let n = w.bytes.len
  for _ in 0..35 { put w 0 }
  for i in 0..n - start { w.bytes[n + 34 - i] = w.bytes[n - 1 - i] }
  w.bytes[start] = 0xfe
  w.bytes[start + 1] = byte (offset % 256)
  w.bytes[start + 2] = byte (offset / 256)
  for i in start + 3..start + 35 { w.bytes[i] = 0 }
  var variant = body.a
  while variant != 0 {
    let v = s.nodes[int variant]
    let tag, ok = parse.unsigned (types.spelling s s.nodes[int v.b]) 255
    if !ok || v.a != 0 then {
      w.failed = true
      return
    }
    let slot = start + 3 + int tag / 8
    w.bytes[slot] = w.bytes[slot] | byte (u64 1 << tag % 8)
    variant = v.next
  }
  w.checks = start + 35
  put w (code types.Byte)
}

-- Only open records and enums count towards a back reference.
-- Distinct specializations of a declaration have different type IDs.
-- The schema reader also opens a frame per enclosing variant except
-- for empty tagged variants. A scalar or back edge opens no frame.
-- A message carries an attachment index in the payload. Only
-- the separately validated attachment table supplies a handle.
fn write w ref Writer, t ref types.Table, s ref types.Source, root u32, required bool = {
  var stack = arr 64 Frame
  var depth = 0
  var id = root
  var child = placement.Value { }
  while !w.failed && t.error.len == 0 {
    if id != 0 then {
      if depth == stack.len then {
        w.failed = true
        return
      }
      var ty = t.items[int id]
      if w.message && (ty.kind == types.Send || ty.kind == types.Receive || ty.kind == types.Cap || ty.kind == types.Program || ty.kind == types.Cell || ty.kind == types.Task) then ty = types.Type { kind = types.U64 }
      let variants = if depth == 0 then byte 0 else stack[depth - 1].variants
      if ty.kind != types.Named then {
        let tag = code ty.kind
        if tag == 0 then {
          w.failed = true
          if required then types.reject t 33 "type has no persistent schema"
          return
        }
        put w tag
        if ty.kind == types.Fixed || ty.kind == types.Bound then word w ty.b
        if ty.kind != types.Prog && ty.a != 0 then {
          if depth + int variants >= stack.len then w.invalid = true
          stack[depth] = Frame { wrapper = id, variants = variants }
          depth = depth + 1
          id = ty.a
          continue
        }
        let width = placement.width ty.kind
        child = if ty.kind == types.Prog then placement.Value { size = 32, alignment = 1 } else placement.Value { size = u32 width, alignment = width }
        id = 0
      } else {
        var distance = u32 0
        var i = depth
        while i > 0 {
          i = i - 1
          if stack[i].id == id then {
            if t.items[int stack[depth - 1].wrapper].kind != types.Link then w.invalid = true
            put w 26
            short w distance
            id = 0
            break
          }
          if stack[i].id != 0 then distance = distance + 1
        }
        if id != 0 then {
          let index = types.member s.definitions s.nodes[int ty.a].token
          if t.values[index].state != fold.VISITED then fold.require t s ty.a 0
          let body = s.nodes[int s.nodes[int ty.a].a]
          if depth + int variants >= stack.len then w.invalid = true
          var frame = Frame { id = id, variants = variants }
          if w.message && depth != 0 && stack[depth - 1].id != 0 then {
            let parent = stack[depth - 1]
            let offset = parent.base + int parent.row.size
            if body.kind == parse.Enumeration && body.b != 0 && types.scalar (types.spelling s s.nodes[int body.b]) == types.Byte then {
              byte_tags w s body offset
              child = placement.Value { size = 1, alignment = 1 }
              id = 0
              continue
            }
            if body.kind == parse.Record then frame.base = placement.aligned offset t.layouts[int id].alignment
          }
          if body.kind == parse.Record then {
            put w 16
            frame.field = body.a
          } else {
            frame.tag = if body.b == 0 then byte 1 else byte 4
            if frame.tag == 4 && types.scalar (types.spelling s s.nodes[int body.b]) != types.U32 then {
              w.failed = true
              if required then types.detail t 33 "only u32 enum tags can persist" s.nodes[int body.b].token 0 id
              return
            }
            put w (if frame.tag == 4 then 27 else 17)
            frame.variant = body.a
            frame.variants = variants + 1
          }
          short w (boot.count s body.a)
          stack[depth] = frame
          depth = depth + 1
          id = 0
        }
      }
    }
    if depth == 0 then return
    let top = depth - 1
    let frame = ref stack[top]
    if frame.wrapper != 0 then {
      child = wrap w t frame.wrapper child
      depth = top
      continue
    }
    if child.alignment != 0 then {
      append w frame.row child
      child = placement.Value { }
    }
    if frame.field != 0 then {
      let field = s.nodes[int frame.field]
      name w (types.spelling s field)
      let value = instance.field_type t s field t.items[int frame.id].b
      id = t.items[int value].plain
      frame.field = field.next
    } else if frame.variant != 0 then {
      close_row w frame
      let v = s.nodes[int frame.variant]
      if frame.tag == 4 && v.a != 0 then put w 0
      name w (types.spelling s v)
      if frame.tag == 4 then {
        let tag, ok = parse.unsigned (types.spelling s s.nodes[int v.b]) 0xffffffff
        if !ok then types.fail t "invalid enum tag" else word w (u32 tag)
      }
      if frame.tag != 4 || v.a != 0 then {
        if depth + int frame.variants > stack.len then w.invalid = true
        short w (boot.count s v.a)
      }
      frame.field = v.a
      frame.variant = v.next
    } else {
      close_row w frame
      child = frame.payload
      if child.alignment == 0 then child.alignment = 1
      if frame.tag != 0 then {
        let offset = placement.aligned (int frame.tag) child.alignment
        if frame.tag > child.alignment then child.alignment = frame.tag
        child.size = extent w (placement.aligned (offset + int child.size) child.alignment)
      } else if child.size == 0 then child.size = 1
      depth = top
    }
  }
}

-- Stored program identities are leaves. Follow only fields written
-- to the schema, independently of any boot interface for the same type.
-- A named child contributes its code identity before its own
-- storage is checked. A refused schema contributes no digest there.
fn digest w ref Writer, t ref types.Table, s ref types.Source, ty u32, required bool -> opt arr 32 byte = {
  write w t s t.items[int ty].plain required
  if required && w.invalid && t.invalid_schema == 0 then t.invalid_schema = u16 (t.member + 1)
  if required && w.failed then types.reject t 33 "schema past 4096 bytes or 64 levels"
  if w.failed || t.error.len != 0 then return None
  Some (sha256 w.bytes[0..w.bytes.len])
}

-- The emitter checks stored extents only after body placement.
fn finish t ref types.Table = {
  if t.error.len == 0 && t.invalid_schema != 0 then {
    t.member = u32 t.invalid_schema - 1
    t.statement = 0
    types.reject t 4 "invalid persistent schema"
  }
}

fn collect t ref types.Table, s ref types.Source, roots ref buffer hash.Identity = {
  for member in s.program {
    let i = int member
    let d = s.definitions[i]
    let n = s.nodes[int d.node]
    if d.roles & resolve.LIVE == 0 || n.kind != parse.Persist then continue
    let ty = instance.field_type t s n 0
    t.member = member
    t.statement = 0
    var w = Writer { }
    if let sum = digest w t s ty true then push roots hash.Identity { member, sum } else return
  }
  finish t
}
