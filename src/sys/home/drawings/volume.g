-- Run the existing filesystem against this named program's private
-- record store. No invitation, network, vault or device grants. branches
-- makes it a project: its root is then the catalogue of its branches. Only
-- a project that the person shares gets anything on links (sys.home.link).
type Start = rec
  root rchan std.fs.Attach,
  id arr 16 byte,
  first int,
  epoch std.fs.Epoch,
  branches bool,
  requests rchan Request,
  links rchan fs.peer.Ends

fn main start Start = {
  var m = fs.Mount { root = clone start.root, filesystem = start.id, first = start.first, last = start.first + fs.tree.FILES - 1, epoch = start.epoch, error = (if start.branches then fs.MOUNT_COLLECTION else 0) }
  let status = fs.restore (ref m) std.fs.Ok
  let requests = clone start.requests
  let _ = spawn coro serve requests
  let _ = spawn coro attach start status
  fs.sessions (ref m) status
}

-- One transport at a time. The next one gets its turn when that has ended.
-- It has the only end of links, so a project that cannot be opened gets none.
fn attach start Start, status std.fs.Status = {
  if status != std.fs.Ok then return
  for ends in start.links {
    fs.peer.whole = true
    fs.peer.attend (arr fs.peer.GRANTS fs.peer.Grant) ends
  }
}

-- Only the owner of this private volume gets this port. A file grant
-- to a program never grants access to historical bodies.
type Request = rec
  id int,
  revision std.fs.Token,
  base bool,
  reply wchan Versions

type Versions = rec status std.fs.Status, sizes arr 3 int, memory opt cap Memory

fn serve requests rchan Request = {
  for r in requests { let _ = send r.reply (versions r.id r.revision r.base) }
}

-- Intersect causal pasts, keeping only actual body writes. A move
-- may repeat a prior value. Multiple maximal common writes mean
-- there is no unambiguous checkpoint for automatic reconciliation.
fn ancestor id int, a int, b int -> std.fs.BlobInfo = {
  var heads = buffer fs.resolver.Head
  for i in 0..fs.publication.groups.len {
    let g = ref fs.publication.groups[i]
    if !fs.resolver.sees (ref fs.publication.groups[a]) i g.edit.stamp || !fs.resolver.sees (ref fs.publication.groups[b]) i g.edit.stamp then continue
    for k in g.start..g.start + g.count {
      let f = ref fs.publication.facts[k]
      if f.id == id && fs.resolver.same f.fields.body.stamp g.edit.stamp then fs.resolver.candidate (ref heads) fs.publication.groups i id f.fields.body
    }
  }
  if heads.len == 1 then try decode std.fs.BlobInfo heads[0].body.bytes else arr 64 byte
}

fn versions id int, revision std.fs.Token, base bool -> Versions = {
  let node = fs.tree.byid id
  if node <= 0 || !std.fs.same (fs.tree.infoat node fs.history.len).revision revision then return Versions { status = std.fs.Conflict }
  var pair = buffer fs.resolver.Head
  for h in fs.projection.currentheads { if h.id == id then push pair h }
  if pair.len != 2 then return Versions { status = std.fs.Conflict }
  var bodies = arr 3 std.fs.BlobInfo
  bodies[0] = try decode std.fs.BlobInfo pair[0].body.bytes
  bodies[1] = try decode std.fs.BlobInfo pair[1].body.bytes
  if base then bodies[2] = ancestor id pair[0].group pair[1].group
  var reply = Versions { }
  var total = 0
  for i in 0..3 {
    let n = load int bodies[i] 8
    if n < 0 || n > std.fs.WINDOW then return Versions { status = std.fs.Full }
    reply.sizes[i] = n
    total = total + n
  }
  if let memory = memcreate ((total + 4095) / 4096 * 4096) then if let bytes = map memory then {
    var offset = 0
    for i in 0..3 {
      if reply.sizes[i] == 0 then continue
      var pinned = fs.blobs.pin (sha256 bodies[i])
      if pinned.status != fs.blobs.Ok then return Versions { status = fs.status pinned.status }
      var start = 0
      while start < reply.sizes[i] {
        let n = std.ui.min fs.blobs.CHUNK (reply.sizes[i] - start)
        let read = fs.blobs.read (ref pinned.pin) start bytes[offset..offset + n]
        if read != fs.blobs.Ok then return Versions { status = fs.status read }
        offset = offset + n
        start = start + n
      }
    }
    reply.memory = Some (clone memory)
    return reply
  }
  Versions { status = std.fs.Full }
}
