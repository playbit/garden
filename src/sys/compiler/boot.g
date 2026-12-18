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

fn named g ref hash.Graph, t ref types.Table, s ref types.Source, ty types.Type, fields slice u32 = {
  let body = s.nodes[int s.nodes[int ty.a].a]
  if body.kind == parse.Record then {
    hash.put g 1
    hash.word g ty.count
    for i in 0..int ty.count { hash.edge g (types.plain t fields[int ty.first + i]) }
    return
  }
  let tags = body.b != 0 && ty.count == 0
  hash.put g (if tags then 7 else if body.b != 0 then 8 else 2)
  if body.b != 0 then hash.put g (byte (types.scalar (types.spelling s s.nodes[int body.b])))
  hash.word g (count s body.a)
  var v = body.a
  var pos = int ty.first
  while v != 0 {
    let item = s.nodes[int v]
    if body.b != 0 then hash.wide g (types.literal t s item.b 0xffffffffffffffff)
    if !tags then {
      let n = count s item.a
      hash.word g n
      for _ in 0..int n {
        hash.edge g (types.plain t fields[pos])
        pos = pos + 1
      }
    }
    v = item.next
  }
}

fn digest t ref types.Table, s ref types.Source, root u32 -> arr 32 byte = {
  push t.items types.Type { }
  let argument = types.argument t s root
  var fields = buffer u32
  types.expand t s fields
  let id = types.plain t argument
  if t.error.len != 0 then return arr 32 byte
  match t.items[int id].kind {
    types.Function | types.Ref | types.View | types.Task | types.Opened | types.Object => {
      types.fail t "a program needs a body, no result and at most one transferable argument"
      return arr 32 byte
    }
    _ => { }
  }
  var g = hash.create t.items.len (fields.len + t.items.len)
  for i in 1..t.items.len {
    let ty = t.items[i]
    if ty.kind == types.Alias || ty.kind == types.List then continue
    hash.begin g (u32 i)
    hash.put g (byte ty.kind)
    match ty.kind {
      types.Named => named g t s ty fields[0..fields.len]
      types.Cap => hash.put g (byte ty.a)
      types.Fixed | types.Bound => {
        hash.wide g (u64 ty.b)
        hash.edge g (types.plain t ty.a)
      }
      _ => { if ty.a != 0 then hash.edge g (types.plain t ty.a) }
    }
    hash.finish g (u32 i)
  }
  if t.error.len != 0 then return arr 32 byte
  let result, issue = hash.compute g id
  if issue.len != 0 then types.fail t issue
  result
}
