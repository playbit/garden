-- A boot type depends on the structure behind every channel, program
-- identity and capability. Each argument of a type is a graph edge.
fn count s ref types.Source, head u32 -> u32 = {
  var p = head
  var n = u32 0
  while p != 0 {
    n = n + 1
    p = s.nodes[int p].next
  }
  n
}

-- Both hashes walk fields in declaration order. A boot field
-- references its structural type node. Code instead writes the
-- field type inline up to the next record or enum. The boot
-- table always has a root at slot zero. Code passes an empty slice.
fn members g ref hash.Graph, t ref types.Table, s ref types.Source, ty types.Type, fields slice u32, first u32, start int -> int = {
  let n = count s first
  hash.word g n
  if fields.len != 0 then {
    for i in 0..int n { hash.edge g fields[start + i] }
  } else {
    var field = first
    while field != 0 && t.error.len == 0 && !g.overflow {
      let f = s.nodes[int field]
      let value = instance.field_type t s f ty.b
      code.put_type g t t.items[int value].plain
      field = f.next
    }
  }
  start + int n
}

fn named g ref hash.Graph, t ref types.Table, s ref types.Source, ty types.Type, fields slice u32 = {
  let body = s.nodes[int s.nodes[int ty.a].a]
  if body.kind == parse.Record then {
    hash.put g 1
    let _ = members g t s ty fields body.a (int ty.first)
    return
  }
  let tags = instance.tag_only s ty
  hash.put g (if tags then 7 else if body.b != 0 then 8 else 2)
  if body.b != 0 then hash.put g (byte (types.scalar (types.spelling s s.nodes[int body.b])))
  hash.word g (count s body.a)
  var v = body.a
  var pos = int ty.first
  while v != 0 {
    let item = s.nodes[int v]
    if body.b != 0 then {
      let tag, ok = parse.unsigned (types.spelling s s.nodes[int item.b]) 0xffffffffffffffff
      if !ok then types.fail t "invalid enum tag" else hash.wide g tag
    }
    if !tags then pos = members g t s ty fields item.a pos
    v = item.next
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
    hash.edge g t.items[int list].a
    list = t.items[int list].b
  }
}

fn transferable kind types.Kind -> bool = {
  match kind {
    types.Function | types.Ref | types.View | types.Task | types.Opened | types.Object => return false
    _ => return true
  }
}

-- A parameterless entry has a Unit interface but no boot edge in
-- its code hash. Expand only the interfaces requested by each graph.
fn check t ref types.Table, s ref types.Source, root u32 -> u32 = {
  push t.items types.Type { }
  let argument = types.argument t s root
  types.normalize t s 1
  if t.error.len != 0 then return 0
  let id = t.items[int argument].plain
  if !transferable t.items[int id].kind then {
    types.fail t "a program needs a body, no result and at most one transferable argument"
    return 0
  }
  id
}

fn digest t ref types.Table, s ref types.Source, fields ref buffer u32, id u32 -> arr 32 byte = {
  types.expand t s fields id t.items.len types.Boot
  if t.error.len != 0 then return arr 32 byte
  var g = hash.create t.items.len (fields.len - 1)
  write g t s fields[0..fields.len]
  if t.error.len != 0 then return arr 32 byte
  let result, issue = hash.compute g id
  if issue.len != 0 then types.fail t issue
  result
}

fn write g ref hash.Graph, t ref types.Table, s ref types.Source, fields slice u32 = {
  for i in 1..t.items.len {
    let ty = t.items[i]
    if ty.first == 0 || ty.kind == types.Alias then continue
    hash.begin g (u32 i)
    hash.put g (byte ty.kind)
    match ty.kind {
      types.Named => named g t s ty fields
      types.Function => {
        signature g t ty.a
        signature g t ty.b
      }
      types.Cap => hash.put g (byte ty.a)
      types.Fixed | types.Bound => {
        hash.wide g (u64 ty.b)
        hash.edge g ty.a
      }
      _ => { if ty.a != 0 then hash.edge g ty.a }
    }
    hash.finish g (u32 i)
  }
}
