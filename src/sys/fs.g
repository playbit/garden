-- Each root attachment introduces a private request/reply pair. A worker
-- owns its handles until that pair closes. Dispatch has no suspension point
-- between checking the base and installing the complete publication.
const SESSIONS int = 8

const HANDLES int = 16
const STAGE_BYTES int = 524288

type Mount = rec
  archive opt cap Space,
  root rchan std.fs.Attach,
  filesystem arr 16 byte,
  epoch std.fs.Epoch,
  first int,
  last int,
  error int

type Handle = rec
  owner int,
  token std.fs.Token,
  node int,
  parent int,
  generation int,
  conditional bool,
  mode int,
  path buffer std.fs.PATH_MAX byte,
  size int,
  cursor int,
  verified bool

-- The receipt belongs to the File ID of the admitted grant. Replay rebuilds
-- the revision chain from the publication.
type Saved = rec
  info std.fs.FileInfo,
  request std.fs.RequestId,
  grant int,
  op int,
  previous int,
  session int,
  closed std.fs.Token,
  sync bool

global files arr HANDLES Handle
global stages arr HANDLES arr STAGE_BYTES byte

const GENERATIONS int = 1024

global history buffer GENERATIONS Saved
global filesystem arr 16 byte
global epoch std.fs.Epoch
global serial u64
global nextid int
global lastid int

fn status s blobs.Status -> std.fs.Status = {
  use std.fs
  if s == blobs.Ok then return fs.Ok
  if s == blobs.Full || s == blobs.Busy then return fs.Full
  if s == blobs.Unavailable then return fs.Unavailable
  fs.Damaged
}

fn key generation int -> std.fs.Digest = {
  var b = arr 16 byte
  store b 0 (load u64 "GRDNFIL1" 0)
  store b 8 generation
  sha256 b
}

fn receipt grant int, id std.fs.RequestId -> int = {
  for i in 0..history.len {
    if history[i].grant == grant && history[i].request.client == id.client && history[i].request.number == id.number then return i + 1
  }
  0
}

fn slot owner int, token std.fs.Token -> int = {
  for i in 0..HANDLES {
    if files[i].owner == owner && std.fs.same files[i].token token then return i
  }
  -1
}

fn issue owner int, node int, mode int, generation int -> int = {
  for i in 0..HANDLES {
    if files[i].owner != 0 then continue
    if serial == 18446744073709551615 then break
    serial = serial + 1
    files[i] = Handle { owner = owner, token = std.fs.Token { epoch, serial }, node = node, mode = mode, generation = generation }
    return i
  }
  -1
}

fn opened owner int, node int, mode int, expected std.fs.Token -> std.fs.Reply = {
  use std.fs
  var info = fs.FileInfo { }
  if node >= 0 then info = tree.infoat node history.len
  if node < 0 && mode == fs.READ then return fs.Reply { status = fs.Missing }
  if node >= 0 && mode == fs.WRITE + fs.EXCLUSIVE then return fs.Reply { status = fs.Occupied }
  if !fs.same expected (fs.any ()) && (node < 0 || !fs.same expected info.revision) then return fs.Reply { status = fs.Conflict }
  if fs.hasblob info then {
    let checked = blobs.pin info.blob
    if checked.status != blobs.Ok then return fs.Reply { status = status checked.status }
  }
  let i = issue owner node mode history.len
  if i < 0 then return fs.Reply { status = fs.Full }
  files[i].verified = true
  fs.Reply { file = files[i].token, info = info }
}

fn openfile owner int, parent int, q ref std.fs.Request, path str -> std.fs.Reply = {
  use std.fs
  if q.mode != fs.READ && q.mode != fs.WRITE && q.mode != fs.WRITE + fs.EXCLUSIVE then return fs.Reply { status = fs.Invalid }
  let anchor, node, start = tree.locate parent path
  var r = opened owner node q.mode q.expected
  if r.status == fs.Ok && q.mode != fs.READ then {
    let f = ref files[slot owner r.file]
    f.conditional = !fs.same q.expected (fs.any ())
    f.parent = anchor
    for b in path[start..path.len] { push f.path b }
  }
  r
}

fn publish i int, owner int, scope int, id std.fs.RequestId, sync bool -> std.fs.Reply = {
  use std.fs
  let f = ref files[i]
  let access = tree.access scope (if f.node >= 0 then f.node else f.parent)
  if access == fs.Missing then return fs.Reply { status = fs.Conflict }
  if access != fs.Ok then return fs.Reply { status = access }
  if f.node >= 0 then {
    let node = ref tree.nodes[f.node]
    let changed = if f.conditional then node.head else node.content
    if changed > f.generation then return fs.Reply { status = fs.Conflict }
    let binding = ref tree.bindings[node.binding]
    f.parent = binding.parent
    trim f.path
    for c in binding.name { push f.path c }
  } else {
    let anchor, node, offset = tree.locate f.parent f.path
    if f.mode == fs.WRITE + fs.EXCLUSIVE && node >= 0 then return fs.Reply { status = fs.Occupied }
    if anchor != f.parent || node >= 0 then return fs.Reply { status = fs.Conflict }
  }
  if history.len == GENERATIONS then return fs.Reply { status = fs.Full }
  let now = walltime ()
  var created = now
  var first = 0
  var file = 0
  if f.node >= 0 then {
    let prev = tree.infoat f.node f.generation
    if fs.hasblob prev then created = load int prev.descriptor 16
    file = prev.file
  } else {
    let count = tree.components f.path
    if count > tree.NODES - tree.nodes.len || nextid < 2 || nextid > lastid || count - 1 > lastid - nextid then return fs.Reply { status = fs.Full }
    first = nextid
    file = first + (count - 1)
  }
  let start = blobs.begin f.size
  if start != blobs.Ok then return fs.Reply { status = status start }
  var pos = 0
  while pos < f.size {
    let end = if f.size - pos > blobs.CHUNK then pos + blobs.CHUNK else f.size
    let wrote = blobs.append stages[i][pos..end]
    if wrote != blobs.Ok then {
      blobs.discard ()
      return fs.Reply { status = status wrote }
    }
    pos = end
  }
  let sealed = blobs.finish created now sync
  if sealed.status != blobs.Ok then {
    blobs.discard ()
    return fs.Reply { status = status sealed.status }
  }
  let info = fs.FileInfo { filesystem, file, fs.Token { epoch, u64 (history.len + 1) }, sealed.pin.id, sealed.pin.descriptor }
  var saved = Saved { info = info, request = id, grant = tree.nodes[scope].id, session = owner, closed = f.token, sync = sync }
  let result = archive.install saved f.parent f.path first sync
  if result != fs.Ok then return fs.Reply { status = result }
  tree.apply f.parent f.path first saved
  fs.Reply { info = info }
}

fn mapped info std.fs.FileInfo -> std.fs.Reply = {
  use std.fs
  let n = load int info.descriptor 8
  if n < 0 || n > blobs.CAPACITY - blobs.HEADER then return fs.Reply { status = fs.Damaged }
  let pages = if n == 0 then 1 else (n + 4095) / 4096
  if let mem = memcreate (pages * 4096) then if let dest = map mem then {
    var pin = blobs.Pin { info.blob, info.descriptor }
    var p = 0
    while p < n {
      let end = if n - p > blobs.CHUNK then p + blobs.CHUNK else n
      let result = blobs.read pin p dest[p..end]
      if result != blobs.Ok then return fs.Reply { status = status result }
      p = end
    }
    return fs.Reply { info = info, memory = Some (clone mem) }
  }
  fs.Reply { status = fs.Full }
}

fn nextentry owner int, iterator ref Handle -> std.fs.Reply = {
  use std.fs
  let binding = tree.visible iterator.cursor iterator.generation
  if binding == 0 then return fs.Reply { status = fs.End }
  let entry = ref tree.bindings[binding]
  let node = entry.node
  let i = issue owner node fs.READ iterator.generation
  if i < 0 then return fs.Reply { status = fs.Full }
  var reply = fs.Reply { file = files[i].token, info = tree.infoat node iterator.generation, count = entry.name.len }
  for j in 0..entry.name.len { reply.data[j] = entry.name[j] }
  iterator.cursor = entry.sibling
  reply
}

fn parentnode owner int, scope int, token std.fs.Token -> std.fs.Status, int = {
  use std.fs
  var node = scope
  if !fs.same token (fs.any ()) then {
    let i = slot owner token
    if i < 0 then return fs.Stale, -1
    if files[i].mode != fs.READ then return fs.Invalid, -1
    node = files[i].node
  }
  return tree.access scope node, node
}

fn mutate owner int, scope int, q ref std.fs.Request, path str -> std.fs.Reply = {
  use std.fs
  if q.request.client == 0 || q.request.number == 0 then return fs.Reply { status = fs.Invalid }
  if q.mode != 0 && (q.op != fs.MOVE || q.mode != fs.EXCLUSIVE) then return fs.Reply { status = fs.Invalid }
  if q.op == fs.MOVE && !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.CrossFilesystem }
  let grant = tree.nodes[scope].id
  let previous = receipt grant q.request
  if previous != 0 then {
    let saved = ref history[previous - 1]
    if saved.op != q.op then return fs.Reply { status = fs.Conflict }
    return fs.Reply { info = saved.info }
  }
  let i = slot owner q.file
  if i < 0 then return fs.Reply { status = fs.Stale }
  if files[i].mode != fs.READ then return fs.Reply { status = fs.Invalid }
  let node = files[i].node
  var parent = -1
  var occupied = -1
  var start = 0
  if q.op == fs.MOVE then {
    if fs.same q.destination (fs.any ()) then return fs.Reply { status = fs.Invalid }
    let access, base = parentnode owner scope q.destination
    if access != fs.Ok then return fs.Reply { status = access }
    let p, child, pos = tree.locate base path
    if tree.endof path pos != path.len then return fs.Reply { status = fs.Missing }
    parent = p
    occupied = child
    start = pos
  }
  let allowed = tree.bindingcheck scope node parent occupied q.mode
  if allowed != fs.Ok then return fs.Reply { status = allowed }
  if history.len == GENERATIONS then return fs.Reply { status = fs.Full }
  let name = path[start..path.len]
  var saved = Saved { request = q.request, grant = grant, op = q.op }
  let stamp = fs.Token { epoch, u64 (history.len + 1) }
  let committed = archive.installedit saved stamp node parent name q.mode
  if committed != fs.Ok then return fs.Reply { status = committed }
  tree.mutate saved stamp node parent name occupied
  fs.Reply { info = saved.info }
}

fn handle owner int, scope int, q ref std.fs.Request, prefix str -> std.fs.Reply = {
  use std.fs
  var path = buffer fs.PATH_MAX byte
  if q.op == fs.OPEN || q.op == fs.MOVE then {
    if q.path.len < 1 || q.path.len > fs.PART then return fs.Reply { status = fs.Invalid }
    for b in prefix { push path b }
    for b in q.path { push path b }
    if tree.components path == 0 then return fs.Reply { status = fs.Invalid }
  }
  if q.op == fs.MOVE || q.op == fs.DELETE then return mutate owner scope q path
  if q.op == fs.OPEN || q.op == fs.LIST then {
    let access, parent = parentnode owner scope q.file
    if access != fs.Ok then return fs.Reply { status = access }
    if q.op == fs.OPEN then return openfile owner parent q path
    let i = issue owner parent fs.LIST history.len
    if i < 0 then return fs.Reply { status = fs.Full }
    files[i].cursor = tree.nodes[parent].child
    return fs.Reply { file = files[i].token }
  }
  if q.op == fs.LOOKUP then {
    if q.offset <= 0 then return fs.Reply { status = fs.Invalid }
    let node = tree.byid q.offset
    if tree.access scope node != fs.Ok then return fs.Reply { status = fs.Missing }
    return opened owner node fs.READ (fs.any ())
  }
  let grant = tree.nodes[scope].id
  let closing = q.op == fs.CLOSE
  if closing && q.mode != 0 && q.mode != fs.SYNC && q.mode != fs.DISCARD then return fs.Reply { status = fs.Invalid }
  if q.op == fs.RECOVER then {
    let saved = receipt grant q.request
    if saved == 0 then return fs.Reply { status = fs.Missing }
    return fs.Reply { info = history[saved - 1].info }
  }
  let i = slot owner q.file
  if i < 0 then {
    if closing && q.mode != fs.DISCARD then {
      let saved = receipt grant q.request
      if saved != 0 then {
        let past = history[saved - 1]
        if past.session == owner && fs.same q.file past.closed then {
          if past.sync != (q.mode == fs.SYNC) then return fs.Reply { status = fs.Invalid }
          return fs.Reply { info = past.info }
        }
      }
    }
    return fs.Reply { status = fs.Stale }
  }
  let f = ref files[i]
  if f.mode == fs.LIST then {
    if q.op == fs.NEXT then return nextentry owner f
    if !closing || q.mode != 0 then return fs.Reply { status = fs.Invalid }
    f.owner = 0
    return fs.Reply { }
  }
  var info = fs.FileInfo { }
  if f.node >= 0 then info = tree.infoat f.node f.generation
  if q.op == fs.INFO then return fs.Reply { info = info }
  if closing then {
    if f.mode == fs.READ && q.mode != 0 then return fs.Reply { status = fs.Invalid }
    if f.mode == fs.READ || q.mode == fs.DISCARD then {
      f.owner = 0
      return fs.Reply { }
    }
    if q.request.client == 0 || q.request.number == 0 then return fs.Reply { status = fs.Invalid }
    f.owner = 0
    if receipt grant q.request != 0 then return fs.Reply { status = fs.Conflict }
    return publish i owner scope q.request (q.mode == fs.SYNC)
  }
  if (q.op == fs.GET || q.op == fs.MAP) && f.mode == fs.READ then {
    if q.op == fs.MAP && !fs.hasblob info then return fs.Reply { status = fs.Missing }
    if !f.verified && fs.hasblob info then {
      let checked = blobs.pin info.blob
      if checked.status != blobs.Ok then return fs.Reply { status = status checked.status }
      f.verified = true
    }
    if q.op == fs.MAP then return mapped info
  }
  if q.op != fs.GET && q.op != fs.PUT then return fs.Reply { status = fs.Invalid }
  if q.offset < 0 || q.count < 0 || q.count > fs.CHUNK then return fs.Reply { status = fs.Invalid }
  if q.op == fs.PUT then {
    if f.mode == fs.READ then return fs.Reply { status = fs.Denied }
    let target = if f.node < 0 then f.parent else f.node
    let access = tree.access scope target
    if access != fs.Ok then return fs.Reply { status = access }
    if q.offset > 9223372036854775807 - q.count then return fs.Reply { status = fs.Invalid }
    if q.count == 0 then return fs.Reply { }
    if q.offset > STAGE_BYTES - q.count then return fs.Reply { status = fs.Full }
    for p in f.size..q.offset { stages[i][p] = 0 }
    for p in 0..q.count { stages[i][q.offset + p] = q.data[p] }
    if q.offset + q.count > f.size then f.size = q.offset + q.count
    return fs.Reply { count = q.count }
  }
  if f.mode != fs.READ then return fs.Reply { status = fs.Denied }
  let size = load int info.descriptor 8
  if q.offset >= size then return fs.Reply { }
  var r = fs.Reply { count = (if q.count < size - q.offset then q.count else size - q.offset) }
  var pin = blobs.Pin { info.blob, info.descriptor }
  r.status = status (blobs.read pin q.offset r.data[0..r.count])
  if r.status != fs.Ok then r.count = 0
  r
}

fn serve slot int, owner int, a std.fs.Attach, mounted std.fs.Status, done wchan int -> int = {
  use std.fs
  var port = a
  var ready = mounted
  var info = fs.FileInfo { }
  var scope = -1
  if ready == fs.Ok && !port.payload then {
    scope = tree.byid port.scope
    ready = tree.access 0 scope
  }
  if ready == fs.Ok && port.payload then {
    let verified = blobs.pin port.blob
    ready = status verified.status
    info = fs.FileInfo { blob = port.blob, descriptor = verified.pin.descriptor }
  }
  if !port.acknowledge || send port.tx fs.Reply { status = ready } && ready == fs.Ok then for message in port.rx {
    var request = message
    var reply = fs.Reply { status = ready }
    var prefix = buffer fs.PART byte
    if request.op == fs.PATH_PREFIX then {
      if request.path.len != fs.PART then break
      for b in request.path { push prefix b }
      if let tail = recv port.rx then request = tail else break
      if request.op != fs.OPEN && request.op != fs.MOVE then break
    }
    if port.payload && request.op != fs.MAP then reply.status = fs.Denied else if ready == fs.Ok then {
      if port.payload then reply = mapped info else reply = handle owner scope request prefix
    }
    if !send port.tx reply then break
  }
  for i in 0..HANDLES { if files[i].owner == owner then files[i].owner = 0 }
  try send done slot
  0
}

fn run m ref Mount, admission std.fs.Status = {
  use std.fs
  var mounted = admission
  filesystem = m.filesystem
  nextid = m.first
  lastid = m.last
  epoch = m.epoch
  push tree.nodes tree.Node { id = 1 }
  push tree.bindings tree.Binding { }
  if mounted == fs.Ok then mounted = archive.restore ()
  if mounted != fs.Ok then print "fs: archive unavailable\n"
  var session = 0
  var workers = arr SESSIONS opt task int
  let notify, retired = channel int 8
  loop {
    select {
      recv m.root a => {
        var slot = -1
        for i in 0..SESSIONS {
          if let t = workers[i] then {
            workers[i] = Some t
          } else {
            slot = i
            break
          }
        }
        if slot >= 0 && session < 9223372036854775807 then {
          session = session + 1
          workers[slot] = Some (go serve slot session a mounted (clone notify))
        } else if a.acknowledge then {
          select {
            send a.tx fs.Reply { status = fs.Full } => { }
            default => { }
          }
        }
      }
      recv retired i => { workers[i] = None }
    }
  }
}

fn main = {
  let admin, boot = endpoint Mount
  var m = try recv boot
  var mounted = status (blobs.failure m.error)
  if let storage = m.archive then {
    let r = recordmount storage
    mounted = if r == 0 then std.fs.Ok else status (blobs.failure r)
  }
  run m mounted
}
