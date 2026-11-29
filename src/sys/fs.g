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
  if s == blobs.Ok then return std.fs.Ok
  if s == blobs.Full || s == blobs.Busy then return std.fs.Full
  if s == blobs.Unavailable then return std.fs.Unavailable
  std.fs.Damaged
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
  var info = std.fs.FileInfo { }
  if node >= 0 then info = tree.infoat node history.len
  if node < 0 && mode == std.fs.READ then return std.fs.Reply { status = std.fs.Missing }
  if node >= 0 && mode == std.fs.WRITE + std.fs.EXCLUSIVE then return std.fs.Reply { status = std.fs.Occupied }
  if !std.fs.same expected (std.fs.any ()) && (node < 0 || !std.fs.same expected info.revision) then return std.fs.Reply { status = std.fs.Conflict }
  if std.fs.hasblob info then {
    let checked = blobs.pin info.blob
    if checked.status != blobs.Ok then return std.fs.Reply { status = status checked.status }
  }
  let i = issue owner node mode history.len
  if i < 0 then return std.fs.Reply { status = std.fs.Full }
  files[i].verified = true
  std.fs.Reply { file = files[i].token, info = info }
}

fn openfile owner int, parent int, q ref std.fs.Request, path str -> std.fs.Reply = {
  if q.mode != std.fs.READ && q.mode != std.fs.WRITE && q.mode != std.fs.WRITE + std.fs.EXCLUSIVE then return std.fs.Reply { status = std.fs.Invalid }
  let anchor, node, start = tree.locate parent path
  var r = opened owner node q.mode q.expected
  if r.status == std.fs.Ok && q.mode != std.fs.READ then {
    let f = ref files[slot owner r.file]
    f.conditional = !std.fs.same q.expected (std.fs.any ())
    f.parent = anchor
    for b in path[start..path.len] { push f.path b }
  }
  r
}

fn publish i int, owner int, scope int, id std.fs.RequestId, sync bool -> std.fs.Reply = {
  let f = ref files[i]
  let access = tree.access scope (if f.node >= 0 then f.node else f.parent)
  if access == std.fs.Missing then return std.fs.Reply { status = std.fs.Conflict }
  if access != std.fs.Ok then return std.fs.Reply { status = access }
  if f.node >= 0 then {
    let node = ref tree.nodes[f.node]
    let changed = if f.conditional then node.head else node.content
    if changed > f.generation then return std.fs.Reply { status = std.fs.Conflict }
    let binding = ref tree.bindings[node.binding]
    f.parent = binding.parent
    trim f.path
    for c in binding.name { push f.path c }
  } else {
    let anchor, node, offset = tree.locate f.parent f.path
    if f.mode == std.fs.WRITE + std.fs.EXCLUSIVE && node >= 0 then return std.fs.Reply { status = std.fs.Occupied }
    if anchor != f.parent || node >= 0 then return std.fs.Reply { status = std.fs.Conflict }
  }
  if history.len == GENERATIONS then return std.fs.Reply { status = std.fs.Full }
  let now = walltime ()
  var created = now
  var first = 0
  var file = 0
  if f.node >= 0 then {
    let prev = tree.infoat f.node f.generation
    if std.fs.hasblob prev then created = load int prev.descriptor 16
    file = prev.file
  } else {
    let count = tree.components f.path
    if count > tree.NODES - tree.nodes.len || nextid < 2 || nextid > lastid || count - 1 > lastid - nextid then return std.fs.Reply { status = std.fs.Full }
    first = nextid
    file = first + (count - 1)
  }
  let start = blobs.begin f.size
  if start != blobs.Ok then return std.fs.Reply { status = status start }
  var pos = 0
  while pos < f.size {
    let end = if f.size - pos > blobs.CHUNK then pos + blobs.CHUNK else f.size
    let wrote = blobs.append stages[i][pos..end]
    if wrote != blobs.Ok then {
      blobs.discard ()
      return std.fs.Reply { status = status wrote }
    }
    pos = end
  }
  let sealed = blobs.finish created now sync
  if sealed.status != blobs.Ok then {
    blobs.discard ()
    return std.fs.Reply { status = status sealed.status }
  }
  let info = std.fs.FileInfo { filesystem, file, std.fs.Token { epoch, u64 (history.len + 1) }, sealed.pin.id, sealed.pin.descriptor }
  var saved = Saved { info = info, request = id, grant = tree.nodes[scope].id, session = owner, closed = f.token, sync = sync }
  let result = archive.install saved f.parent f.path first sync
  if result != std.fs.Ok then return std.fs.Reply { status = result }
  tree.apply f.parent f.path first saved
  std.fs.Reply { info = info }
}

fn mapped info std.fs.FileInfo -> std.fs.Reply = {
  let n = load int info.descriptor 8
  if n < 0 || n > blobs.CAPACITY - blobs.HEADER then return std.fs.Reply { status = std.fs.Damaged }
  let pages = if n == 0 then 1 else (n + 4095) / 4096
  if let mem = memcreate (pages * 4096) then if let dest = map mem then {
    var pin = blobs.Pin { info.blob, info.descriptor }
    var p = 0
    while p < n {
      let end = if n - p > blobs.CHUNK then p + blobs.CHUNK else n
      let result = blobs.read pin p dest[p..end]
      if result != blobs.Ok then return std.fs.Reply { status = status result }
      p = end
    }
    return std.fs.Reply { info = info, memory = Some (clone mem) }
  }
  std.fs.Reply { status = std.fs.Full }
}

fn nextentry owner int, iterator ref Handle -> std.fs.Reply = {
  let binding = tree.visible iterator.cursor iterator.generation
  if binding == 0 then return std.fs.Reply { status = std.fs.End }
  let entry = ref tree.bindings[binding]
  let node = entry.node
  let i = issue owner node std.fs.READ iterator.generation
  if i < 0 then return std.fs.Reply { status = std.fs.Full }
  var reply = std.fs.Reply { file = files[i].token, info = tree.infoat node iterator.generation, count = entry.name.len }
  for j in 0..entry.name.len { reply.data[j] = entry.name[j] }
  iterator.cursor = entry.sibling
  reply
}

fn parentnode owner int, scope int, token std.fs.Token -> std.fs.Status, int = {
  var node = scope
  if !std.fs.same token (std.fs.any ()) then {
    let i = slot owner token
    if i < 0 then return std.fs.Stale, -1
    if files[i].mode != std.fs.READ then return std.fs.Invalid, -1
    node = files[i].node
  }
  return tree.access scope node, node
}

fn mutate owner int, scope int, q ref std.fs.Request, path str -> std.fs.Reply = {
  if q.request.client == 0 || q.request.number == 0 then return std.fs.Reply { status = std.fs.Invalid }
  if q.mode != 0 && (q.op != std.fs.MOVE || q.mode != std.fs.EXCLUSIVE) then return std.fs.Reply { status = std.fs.Invalid }
  if q.op == std.fs.MOVE && !blobs.same q.filesystem filesystem then return std.fs.Reply { status = std.fs.CrossFilesystem }
  let grant = tree.nodes[scope].id
  let previous = receipt grant q.request
  if previous != 0 then {
    let saved = ref history[previous - 1]
    if saved.op != q.op then return std.fs.Reply { status = std.fs.Conflict }
    return std.fs.Reply { info = saved.info }
  }
  let i = slot owner q.file
  if i < 0 then return std.fs.Reply { status = std.fs.Stale }
  if files[i].mode != std.fs.READ then return std.fs.Reply { status = std.fs.Invalid }
  let node = files[i].node
  var parent = -1
  var occupied = -1
  var start = 0
  if q.op == std.fs.MOVE then {
    if std.fs.same q.destination (std.fs.any ()) then return std.fs.Reply { status = std.fs.Invalid }
    let access, base = parentnode owner scope q.destination
    if access != std.fs.Ok then return std.fs.Reply { status = access }
    let p, child, pos = tree.locate base path
    if tree.endof path pos != path.len then return std.fs.Reply { status = std.fs.Missing }
    parent = p
    occupied = child
    start = pos
  }
  let allowed = tree.bindingcheck scope node parent occupied q.mode
  if allowed != std.fs.Ok then return std.fs.Reply { status = allowed }
  if history.len == GENERATIONS then return std.fs.Reply { status = std.fs.Full }
  let name = path[start..path.len]
  var saved = Saved { request = q.request, grant = grant, op = q.op }
  let stamp = std.fs.Token { epoch, u64 (history.len + 1) }
  let committed = archive.installedit saved stamp node parent name q.mode
  if committed != std.fs.Ok then return std.fs.Reply { status = committed }
  tree.mutate saved stamp node parent name occupied
  std.fs.Reply { info = saved.info }
}

fn handle owner int, scope int, q ref std.fs.Request, prefix str -> std.fs.Reply = {
  var path = buffer std.fs.PATH_MAX byte
  if q.op == std.fs.OPEN || q.op == std.fs.MOVE then {
    if q.path.len < 1 || q.path.len > std.fs.PART then return std.fs.Reply { status = std.fs.Invalid }
    for b in prefix { push path b }
    for b in q.path { push path b }
    if tree.components path == 0 then return std.fs.Reply { status = std.fs.Invalid }
  }
  if q.op == std.fs.MOVE || q.op == std.fs.DELETE then return mutate owner scope q path
  if q.op == std.fs.OPEN || q.op == std.fs.LIST then {
    let access, parent = parentnode owner scope q.file
    if access != std.fs.Ok then return std.fs.Reply { status = access }
    if q.op == std.fs.OPEN then return openfile owner parent q path
    let i = issue owner parent std.fs.LIST history.len
    if i < 0 then return std.fs.Reply { status = std.fs.Full }
    files[i].cursor = tree.nodes[parent].child
    return std.fs.Reply { file = files[i].token }
  }
  if q.op == std.fs.LOOKUP then {
    if q.offset <= 0 then return std.fs.Reply { status = std.fs.Invalid }
    let node = tree.byid q.offset
    if tree.access scope node != std.fs.Ok then return std.fs.Reply { status = std.fs.Missing }
    return opened owner node std.fs.READ (std.fs.any ())
  }
  let grant = tree.nodes[scope].id
  let closing = q.op == std.fs.CLOSE
  if closing && q.mode != 0 && q.mode != std.fs.SYNC && q.mode != std.fs.DISCARD then return std.fs.Reply { status = std.fs.Invalid }
  if q.op == std.fs.RECOVER then {
    let saved = receipt grant q.request
    if saved == 0 then return std.fs.Reply { status = std.fs.Missing }
    return std.fs.Reply { info = history[saved - 1].info }
  }
  let i = slot owner q.file
  if i < 0 then {
    if closing && q.mode != std.fs.DISCARD then {
      let saved = receipt grant q.request
      if saved != 0 then {
        let past = history[saved - 1]
        if past.session == owner && std.fs.same q.file past.closed then {
          if past.sync != (q.mode == std.fs.SYNC) then return std.fs.Reply { status = std.fs.Invalid }
          return std.fs.Reply { info = past.info }
        }
      }
    }
    return std.fs.Reply { status = std.fs.Stale }
  }
  let f = ref files[i]
  if f.mode == std.fs.LIST then {
    if q.op == std.fs.NEXT then return nextentry owner f
    if !closing || q.mode != 0 then return std.fs.Reply { status = std.fs.Invalid }
    f.owner = 0
    return std.fs.Reply { }
  }
  var info = std.fs.FileInfo { }
  if f.node >= 0 then info = tree.infoat f.node f.generation
  if q.op == std.fs.INFO then return std.fs.Reply { info = info }
  if closing then {
    if f.mode == std.fs.READ && q.mode != 0 then return std.fs.Reply { status = std.fs.Invalid }
    if f.mode == std.fs.READ || q.mode == std.fs.DISCARD then {
      f.owner = 0
      return std.fs.Reply { }
    }
    if q.request.client == 0 || q.request.number == 0 then return std.fs.Reply { status = std.fs.Invalid }
    f.owner = 0
    if receipt grant q.request != 0 then return std.fs.Reply { status = std.fs.Conflict }
    return publish i owner scope q.request (q.mode == std.fs.SYNC)
  }
  if (q.op == std.fs.GET || q.op == std.fs.MAP) && f.mode == std.fs.READ then {
    if q.op == std.fs.MAP && !std.fs.hasblob info then return std.fs.Reply { status = std.fs.Missing }
    if !f.verified && std.fs.hasblob info then {
      let checked = blobs.pin info.blob
      if checked.status != blobs.Ok then return std.fs.Reply { status = status checked.status }
      f.verified = true
    }
    if q.op == std.fs.MAP then return mapped info
  }
  if q.op != std.fs.GET && q.op != std.fs.PUT then return std.fs.Reply { status = std.fs.Invalid }
  if q.offset < 0 || q.count < 0 || q.count > std.fs.CHUNK then return std.fs.Reply { status = std.fs.Invalid }
  if q.op == std.fs.PUT then {
    if f.mode == std.fs.READ then return std.fs.Reply { status = std.fs.Denied }
    let target = if f.node < 0 then f.parent else f.node
    let access = tree.access scope target
    if access != std.fs.Ok then return std.fs.Reply { status = access }
    if q.offset > 9223372036854775807 - q.count then return std.fs.Reply { status = std.fs.Invalid }
    if q.count == 0 then return std.fs.Reply { }
    if q.offset > STAGE_BYTES - q.count then return std.fs.Reply { status = std.fs.Full }
    for p in f.size..q.offset { stages[i][p] = 0 }
    for p in 0..q.count { stages[i][q.offset + p] = q.data[p] }
    if q.offset + q.count > f.size then f.size = q.offset + q.count
    return std.fs.Reply { count = q.count }
  }
  if f.mode != std.fs.READ then return std.fs.Reply { status = std.fs.Denied }
  let size = load int info.descriptor 8
  if q.offset >= size then return std.fs.Reply { }
  var r = std.fs.Reply { count = (if q.count < size - q.offset then q.count else size - q.offset) }
  var pin = blobs.Pin { info.blob, info.descriptor }
  r.status = status (blobs.read pin q.offset r.data[0..r.count])
  if r.status != std.fs.Ok then r.count = 0
  r
}

fn serve slot int, owner int, a std.fs.Attach, mounted std.fs.Status, done wchan int -> int = {
  var port = a
  var ready = mounted
  var info = std.fs.FileInfo { }
  var scope = -1
  if ready == std.fs.Ok && !port.payload then {
    scope = tree.byid port.scope
    ready = tree.access 0 scope
  }
  if ready == std.fs.Ok && port.payload then {
    let verified = blobs.pin port.blob
    ready = status verified.status
    info = std.fs.FileInfo { blob = port.blob, descriptor = verified.pin.descriptor }
  }
  if !port.acknowledge || send port.tx std.fs.Reply { status = ready } && ready == std.fs.Ok then for message in port.rx {
    var request = message
    var reply = std.fs.Reply { status = ready }
    var prefix = buffer std.fs.PART byte
    if request.op == std.fs.PATH_PREFIX then {
      if request.path.len != std.fs.PART then break
      for b in request.path { push prefix b }
      if let tail = recv port.rx then request = tail else break
      if request.op != std.fs.OPEN && request.op != std.fs.MOVE then break
    }
    if port.payload && request.op != std.fs.MAP then reply.status = std.fs.Denied else if ready == std.fs.Ok then {
      if port.payload then reply = mapped info else reply = handle owner scope request prefix
    }
    if !send port.tx reply then break
  }
  for i in 0..HANDLES { if files[i].owner == owner then files[i].owner = 0 }
  try send done slot
  0
}

fn run m ref Mount, admission std.fs.Status = {
  var mounted = admission
  filesystem = m.filesystem
  nextid = m.first
  lastid = m.last
  epoch = m.epoch
  push tree.nodes tree.Node { id = 1 }
  push tree.bindings tree.Binding { }
  if mounted == std.fs.Ok then mounted = archive.restore ()
  if mounted != std.fs.Ok then print "fs: archive unavailable\n"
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
            send a.tx std.fs.Reply { status = std.fs.Full } => { }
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
