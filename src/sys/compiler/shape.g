-- Persistent values use the stored representation in lib/schema.h.
-- Field and variant names survive. Declaration names do not.
type Writer = rec bytes buffer 4096 byte, failed bool, invalid bool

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

type Frame = rec
  id u32,
  variant u32,
  field u32,
  tagged bool,
  wrapper u32,
  linked bool,
  in_slice bool,
  fixed bool,
  in_object bool,
  variants byte

-- Only a link can hide an array from inline layout. Keep the
-- outermost wrapper of each run until named elements have layouts.
-- Type zero marks a schema already known to be invalid.
type Check = rec member u16, ty u16

fn wrapper k types.Kind -> bool = k == types.Optional || k == types.Fixed || k == types.Bound

fn fits t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer placement.Value, start u32 -> bool = {
  var path = buffer 64 u32
  var id = start
  while wrapper t.items[int id].kind {
    push path id
    id = t.items[int id].a
  }
  let ty = t.items[int id]
  var alignment = placement.width ty.kind
  var size = int alignment
  match ty.kind {
    types.Named => {
      placement.layout t tree fields values id
      if t.error.len != 0 then return false
      let value = values[int id]
      alignment = value.alignment
      size = int value.size
    }
    types.Slice | types.Object => size = 16
    types.Prog => {
      size = 32
      alignment = 1
    }
    _ => { }
  }
  var link = ty.kind == types.Link
  var i = path.len
  while i > 0 {
    i = i - 1
    let layer = t.items[int path[i]]
    if layer.kind == types.Optional then {
      if !link then size = placement.aligned (size + int alignment) alignment
    } else {
      size = placement.array_bytes layer (u32 size)
      if layer.kind == types.Bound then alignment = 8
    }
    if size > 0xffffffff then return false
    link = false
  }
  true
}

-- Only open records and enums count towards a back reference.
-- Distinct specializations of a declaration have different type IDs.
-- The schema reader also opens a frame per enclosing variant except
-- for empty tagged variants. A scalar or back edge opens no frame.
-- A link terminates inline layout, but the stored schema
-- still describes its target. Arrays need fixed elements
-- and an object cannot own a slice through inline fields.
fn write w ref Writer, t ref types.Table, s ref types.Source, root u32, required bool = {
  var stack = arr 64 Frame
  var depth = 0
  var id = root
  while !w.failed && t.error.len == 0 {
    if id != 0 then {
      if depth == stack.len then {
        w.failed = true
        return
      }
      let ty = t.items[int id]
      let in_slice = depth != 0 && stack[depth - 1].in_slice
      let fixed = depth != 0 && stack[depth - 1].fixed
      let in_object = depth != 0 && stack[depth - 1].in_object
      let variants = if depth == 0 then byte 0 else stack[depth - 1].variants
      let linked = depth != 0 && stack[depth - 1].linked
      if required && linked && wrapper ty.kind && !wrapper t.items[int stack[depth - 1].wrapper].kind then push t.schema_checks Check { u16 t.member, u16 id }
      if ty.kind != types.Named then {
        if in_slice then {
          match ty.kind {
            types.Link | types.Slice | types.Object | types.Array | types.Buffer | types.Packed => w.invalid = true
            _ => { }
          }
        }
        let variable = ty.kind == types.Array || ty.kind == types.Buffer || ty.kind == types.Packed
        if fixed && variable || in_object && ty.kind == types.Slice then w.invalid = true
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
          let array = ty.kind == types.Array || ty.kind == types.Buffer || ty.kind == types.Fixed || ty.kind == types.Bound
          stack[depth] = Frame { wrapper = id, linked = linked || ty.kind == types.Link, in_slice = in_slice || ty.kind == types.Slice, fixed = array || fixed && ty.kind == types.Optional, in_object = ty.kind == types.Object || in_object && ty.kind != types.Link, variants = variants }
          depth = depth + 1
          id = ty.a
          continue
        }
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
          var frame = Frame { id = id, linked = linked, in_slice = in_slice, fixed = fixed, in_object = in_object, variants = variants }
          if body.kind == parse.Record then {
            put w 16
            frame.field = body.a
          } else {
            frame.tagged = body.b != 0
            if frame.tagged && types.scalar (types.spelling s s.nodes[int body.b]) != types.U32 then {
              w.failed = true
              if required then types.reject t 33 "only u32 enum tags can persist"
              return
            }
            put w (if frame.tagged then 27 else 17)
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
    let frame = stack[top]
    if frame.field != 0 then {
      let field = s.nodes[int frame.field]
      name w (types.spelling s field)
      let value = instance.field_type t s field t.items[int frame.id].b
      id = t.items[int value].plain
      stack[top].field = field.next
    } else if frame.variant != 0 then {
      let v = s.nodes[int frame.variant]
      if frame.tagged && v.a != 0 then put w 0
      name w (types.spelling s v)
      if frame.tagged then {
        let tag, ok = parse.unsigned (types.spelling s s.nodes[int v.b]) 0xffffffff
        if !ok then types.fail t "invalid enum tag" else word w (u32 tag)
      }
      if !frame.tagged || v.a != 0 then {
        if depth + int frame.variants > stack.len then w.invalid = true
        short w (boot.count s v.a)
      }
      stack[top].field = v.a
      stack[top].variant = v.next
    } else depth = top
  }
}

type Root = rec member u32, digest arr 32 byte

-- Stored program identities are leaves. Follow only fields written
-- to the schema, independently of any boot interface for the same type.
-- A named child contributes its code identity before its own
-- storage is checked. A refused schema contributes no digest there.
fn digest w ref Writer, t ref types.Table, s ref types.Source, ty u32, required bool -> opt arr 32 byte = {
  write w t s t.items[int ty].plain required
  if required && w.invalid then push t.schema_checks Check { u16 t.member, 0 }
  if required && w.failed then types.reject t 33 "schema past 4096 bytes or 64 levels"
  if w.failed || t.error.len != 0 then return None
  Some (sha256 w.bytes[0..w.bytes.len])
}

-- The emitter checks stored extents only after body placement.
fn finish t ref types.Table, tree ref types.Source, fields ref buffer u32, values ref buffer placement.Value = {
  if t.error.len != 0 then return
  for check in t.schema_checks {
    t.member = u32 check.member
    t.statement = 0
    if check.ty == 0 || !fits t tree fields values (u32 check.ty) then {
      types.reject t 4 "invalid persistent schema"
      return
    }
  }
}

fn collect t ref types.Table, s ref types.Source, roots ref buffer Root = {
  for member in s.program {
    let i = int member
    let d = s.definitions[i]
    let n = s.nodes[int d.node]
    if d.roles & resolve.LIVE == 0 || n.kind != parse.Persist then continue
    let ty = instance.field_type t s n 0
    t.member = member
    t.statement = 0
    var w = Writer { }
    if let hash = digest w t s ty true then push roots Root { member, hash } else return
  }
  var fields = buffer u32
  var values = buffer placement.Value
  finish t s fields values
}
