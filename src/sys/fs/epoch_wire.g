-- Plain local evidence produced after verification. All fixed records below
-- have explicit little-endian fields and no padding (docs/store.md).
const STATEMENTS int = 64

const CLOSES int = 16
const FACTS int = 256

-- A close can reserve enough fact slots for a member before its edit arrives.
const MEMBER_FACTS int = 64

const BYTES int = 65536

type Header = rec
  magic u64,
  fs arr 16 byte,
  kind u64,
  epoch std.fs.Digest,
  digest std.fs.Digest

type Edit = rec
  stamp resolver.Stamp,
  author u64,
  label u32,
  deps u32,
  facts u32,
  reserved u32

type Dependency = rec clock u64, key epochs.Key

type Fact = rec
  op resolver.Op,
  name u32,
  kind u32,
  body u32,
  id int,
  parent int,
  rank u64,
  origin resolver.Stamp,
  content resolver.Stamp,
  metadata resolver.Stamp,
  alias resolver.Stamp,
  target std.fs.FileRef

fn prefix kind u64, epoch std.fs.Digest, digest std.fs.Digest -> buffer byte = {
  var bytes = buffer byte
  let h = Header { load u64 "GRDNEPC1" 0, filesystem, kind, epoch, digest }
  for b in encode h { push bytes b }
  bytes
}

fn founding head std.fs.Digest -> buffer byte = prefix 0 head (arr 32 byte)

fn close previous std.fs.Digest, next epochs.Close -> buffer byte = {
  var bytes = prefix 1 previous next.head
  var keys = buffer epochs.Key
  for key in next.members {
    push keys key
    var i = keys.len - 1
    while i > 0 && resolver.names.compare (encode keys[i - 1]) (encode key) > 0 {
      keys[i] = keys[i - 1]
      i = i - 1
    }
    keys[i] = key
  }
  for key in keys { for b in encode key { push bytes b } }
  bytes
}

fn statement s epochs.Save, changes view resolver.Fact -> buffer byte = {
  use std.fs
  var bytes = prefix 2 s.epoch s.key.digest
  let e = s.edit
  assert s.deps.len == e.context.len && fs.same s.key.publication (publication.token e.stamp)
  let h = Edit { e.stamp, e.author, u32 e.label.len, u32 s.deps.len, u32 changes.len, 0 }
  for b in encode h { push bytes b }
  for b in e.label { push bytes b }
  for i in 0..s.deps.len {
    assert fs.same s.deps[i].publication (publication.token e.context[i])
    let d = Dependency { e.context[i].clock, s.deps[i] }
    for b in encode d { push bytes b }
  }
  for f in changes {
    let v = f.fields
    var target = fs.FileRef { }
    if v.alias.target.id != 0 then target = fs.FileRef { publication.domains[v.alias.target.fs - 1], v.alias.target.id }
    let fixed = Fact { f.op, u32 f.name.len, u32 v.kind.bytes.len, u32 v.body.bytes.len, f.id, f.parent, f.rank, f.origin, v.body.stamp, v.kind.stamp, v.alias.stamp, target }
    for b in encode fixed { push bytes b }
    for b in f.name { push bytes b }
    for b in v.kind.bytes { push bytes b }
    for b in v.body.bytes { push bytes b }
  }
  bytes
}

fn unpack h Header, bytes str, saves ref buffer epochs.Save, facts ref buffer resolver.Fact -> bool = {
  if bytes.len < 56 then return false
  let e = try decode Edit bytes[0..56]
  if e.reserved != 0 || e.label > 255 || e.deps > u32 STATEMENTS || e.facts == 0 || int e.facts > FACTS - facts.len then return false
  var pos = 56 + int e.label
  if pos + int e.deps * 64 > bytes.len then return false
  let label = bytes[56..pos]
  var ctx = buffer resolver.Stamp
  var deps = buffer epochs.Key
  for _ in 0..int e.deps {
    let d = try decode Dependency bytes[pos..pos + 64]
    push deps d.key
    push ctx resolver.Stamp { d.clock, d.key.publication.epoch, d.key.publication.serial }
    pos = pos + 64
  }
  let start = facts.len
  for _ in 0..int e.facts {
    if bytes.len - pos < 192 then return false
    if let f = decode Fact bytes[pos..pos + 192] then {
      pos = pos + 192
      let end = pos + int f.name + int f.kind + int f.body
      if f.name > 255 || f.kind > 255 || f.body != 0 && f.body != 64 || end > bytes.len || f.target.file < 0 then return false
      let name = bytes[pos..pos + int f.name]
      let kind = bytes[pos + int f.name..end - int f.body]
      let body = bytes[end - int f.body..end]
      var info = std.fs.FileInfo { }
      if f.body != 0 then {
        info.descriptor = try decode std.fs.BlobInfo body
        info.blob = sha256 body
        if !archive.validbody info then return false
      }
      if f.target.file != 0 then info.alias = Some f.target else if !blobs.same f.target.filesystem (arr 16 byte) then return false
      let fields = resolver.Fields { resolver.Value { f.content, body }, resolver.Value { f.metadata, kind }, resolver.Alias { f.alias, publication.target info } }
      push facts resolver.Fact { f.op, f.id, fields, f.parent, name, f.rank, f.origin }
      pos = end
    } else return false
  }
  let edit = resolver.Edit { e.stamp, 1, e.author, label, ctx }
  if pos != bytes.len || !resolver.wellformed edit facts[start..facts.len] then return false
  push saves epochs.Save { h.epoch, epochs.Key { publication.token e.stamp, h.digest }, deps, edit, start, int e.facts }
  true
}
