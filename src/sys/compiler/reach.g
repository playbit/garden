-- One executable from the already verified source closure. A target
-- named by prog contributes a requirement. Its own edges matter here
-- only when an ordinary call reaches it too.
fn mark s ref snapshot.Snapshot, b ref bind.Bindings = {
  for i in 0..s.definitions.len { s.definitions[i].roles = 0 }
  var queue = buffer u32
  s.definitions[s.root].roles = resolve.LIVE
  push queue (u32 s.root)
  var next = 0
  while next < queue.len {
    let d = s.definitions[int queue[next]]
    next = next + 1
    for i in 0..d.count {
      let e = b.edges[int d.edge + i]
      let old = s.definitions[int e.target].roles
      if old & resolve.LIVE == 0 && e.roles & resolve.LIVE != 0 then push queue e.target
      s.definitions[int e.target].roles = old | e.roles
    }
  }
}

type Manifest = rec assets buffer 60 arr 32 byte, pins buffer arr 32 byte

fn asset m ref Manifest, digest arr 32 byte -> bool = {
  var at_slot = 0
  while at_slot < m.assets.len {
    let order = hash.compare m.assets[at_slot] digest
    if order == 0 then return true
    if order > 0 then break
    at_slot = at_slot + 1
  }
  if m.assets.len == 60 then return false
  var end = m.assets.len
  push m.assets digest
  while end > at_slot {
    m.assets[end] = m.assets[end - 1]
    end = end - 1
  }
  m.assets[at_slot] = digest
  true
}

fn pin text str -> opt arr 32 byte = {
  if text.len != 66 then return None
  var id = arr 32 byte
  var bits = byte 0
  for i in 0..64 {
    let c = text[i + 1]
    var digit = byte 0
    if c >= 48 && c <= 57 then digit = c - 48 else if c >= 97 && c <= 102 then digit = c - 87 else return None
    id[i / 2] = id[i / 2] * 16 + digit
    bits = bits | digit
  }
  if bits == 0 then return None
  id
}

-- Distinct blobs share a slot only when their full digests match.
-- Keep one binary pin per named constant until code hashes are known.
fn read m ref Manifest, s ref types.Source -> str = {
  for d in s.definitions {
    if d.roles & resolve.LIVE == 0 then continue
    let decl = s.nodes[int d.node]
    if decl.kind != parse.Constant then continue
    let expr = s.nodes[int decl.b]
    if expr.kind == parse.Blob then {
      let text = types.spelling s expr
      let digest = try std.base58.decode32 text[1..text.len - 1]
      if !asset m digest then return "more than 60 assets"
    }
    if d.roles & resolve.BINARY != 0 then {
      var value = expr
      for _ in 0..s.definitions.len {
        if value.kind != parse.Name then break
        let token = s.refs[int value.token]
        if token == 0 || token >= 0x80000000 then break
        let target = s.nodes[int (types.owner s (token - 1))]
        if target.kind != parse.Constant then break
        value = s.nodes[int target.b]
      }
      if value.kind != parse.String then return "expected a binary digest"
      if let digest = pin (types.spelling s value) then push m.pins digest else return "invalid binary digest"
    }
  }
  ""
}
