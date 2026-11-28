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
  base int,
  mode int,
  name buffer 255 byte,
  size int

-- The originating session and consumed token live only until restart.
-- A reattached root holder recovers the durable outcome by request ID.
type Saved = rec
  info std.fs.FileInfo,
  request std.fs.RequestId,
  name buffer 255 byte,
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

-- One small immutable record is the commit point for both the binding
-- and its receipt. Its sequence is contiguous, starting at 1.
fn restore -> std.fs.Status = {
  for i in 0..GENERATIONS {
    let k = key (i + 1)
    var wire = arr 423 byte
    let n = recordread k 0 wire[0..0]
    if n == -66 then return std.fs.Ok
    if n < 0 then return status (blobs.failure n)
    if !(n > 168 && n <= wire.len) then return std.fs.Damaged
    let read = recordread k 0 wire[0..n]
    if read < 0 then return status (blobs.failure read)
    if read != n then return std.fs.Damaged
    if !blobs.same wire[0..8] "GRDNFIL1" then return std.fs.Damaged
    var saved = Saved { }
    saved.request = try decode std.fs.RequestId wire[8..24]
    saved.info = try decode std.fs.FileInfo wire[24..168]
    if !(saved.info.revision.serial == u64 (i + 1) && saved.info.file > 1) then return std.fs.Damaged
    if !blobs.same saved.info.filesystem filesystem then return std.fs.Damaged
    if !blobs.same saved.info.blob (sha256 saved.info.descriptor) then return std.fs.Damaged
    if !resolver.names.component wire[168..n] then return std.fs.Damaged
    for b in wire[168..n] { push saved.name b }
    push history saved
    if saved.info.file >= nextid && saved.info.file <= lastid then nextid = saved.info.file + 1
  }
  std.fs.Ok
}

fn install saved ref Saved, sync bool -> std.fs.Status = {
  let n = 168 + saved.name.len
  var wire = arr 423 byte
  store wire 0 (load u64 "GRDNFIL1" 0)
  store wire 8 saved.request
  store wire 24 saved.info
  for i in 0..saved.name.len { wire[168 + i] = saved.name[i] }
  let start = recordstage n
  if start < 0 then return status (blobs.failure start)
  let wrote = recordwrite 0 wire[0..n]
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let k = key (int saved.info.revision.serial)
  let committed = if sync then recordfinish k else recordpublish k
  if committed < 0 then return status (blobs.failure committed)
  std.fs.Ok
}

fn latest name str -> int = {
  var i = history.len
  while i > 0 {
    if blobs.same history[i - 1].name name then return i
    i = i - 1
  }
  0
}

fn receipt id std.fs.RequestId -> int = {
  for i in 0..history.len {
    if history[i].request.client == id.client && history[i].request.number == id.number then return i + 1
  }
  0
}

fn openfile owner int, q ref std.fs.Request -> std.fs.Reply = {
  if q.count < 1 || q.count > 255 then return std.fs.Reply { status = std.fs.Invalid }
  if q.mode != std.fs.READ && q.mode != std.fs.WRITE && q.mode != std.fs.WRITE + std.fs.EXCLUSIVE then return std.fs.Reply { status = std.fs.Invalid }
  let name = q.data[0..q.count]
  if !resolver.names.component name then return std.fs.Reply { status = std.fs.Invalid }
  let base = latest name
  if base == 0 && q.mode == std.fs.READ then return std.fs.Reply { status = std.fs.Missing }
  if base != 0 && q.mode == std.fs.WRITE + std.fs.EXCLUSIVE then return std.fs.Reply { status = std.fs.Occupied }
  if !std.fs.same q.expected (std.fs.any ()) then {
    if base == 0 || !std.fs.same q.expected history[base - 1].info.revision then return std.fs.Reply { status = std.fs.Conflict }
  }
  var info = std.fs.FileInfo { }
  if base != 0 then {
    info = history[base - 1].info
    let checked = blobs.pin info.blob
    if checked.status != blobs.Ok then return std.fs.Reply { status = status checked.status }
  }
  for i in 0..HANDLES {
    if files[i].owner != 0 then continue
    if serial == 18446744073709551615 then break
    serial = serial + 1
    let token = std.fs.Token { epoch, serial }
    files[i] = Handle { owner = owner, token = token, base = base, mode = q.mode }
    for b in name { push files[i].name b }
    return std.fs.Reply { file = token, info = info }
  }
  std.fs.Reply { status = std.fs.Full }
}

fn publish i int, owner int, id std.fs.RequestId, sync bool -> std.fs.Reply = {
  let f = files[i]
  if latest f.name != f.base then {
    if f.mode == std.fs.WRITE + std.fs.EXCLUSIVE then return std.fs.Reply { status = std.fs.Occupied }
    return std.fs.Reply { status = std.fs.Conflict }
  }
  if history.len == GENERATIONS || f.base == 0 && (nextid < 2 || nextid > lastid) then return std.fs.Reply { status = std.fs.Full }
  let now = walltime ()
  var created = now
  var file = nextid
  if f.base != 0 then {
    let prev = history[f.base - 1].info
    created = load int prev.descriptor 16
    file = prev.file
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
  var saved = Saved { info, id, f.name, owner, f.token, sync }
  let result = install saved sync
  if result != std.fs.Ok then return std.fs.Reply { status = result }
  push history saved
  if f.base == 0 then nextid = nextid + 1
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

fn handle owner int, q ref std.fs.Request -> std.fs.Reply = {
  if q.op == std.fs.OPEN then return openfile owner q
  let closing = q.op == std.fs.CLOSE
  if closing && q.mode != 0 && q.mode != std.fs.SYNC && q.mode != std.fs.DISCARD then return std.fs.Reply { status = std.fs.Invalid }
  if q.op == std.fs.RECOVER then {
    let saved = receipt q.request
    if saved == 0 then return std.fs.Reply { status = std.fs.Missing }
    return std.fs.Reply { info = history[saved - 1].info }
  }
  var i = 0
  while i < HANDLES {
    if files[i].owner == owner && std.fs.same q.file files[i].token then break
    i = i + 1
  }
  if i == HANDLES then {
    if closing && q.mode != std.fs.DISCARD then {
      let saved = receipt q.request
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
  var info = std.fs.FileInfo { }
  if f.base != 0 then info = history[f.base - 1].info
  if q.op == std.fs.INFO then return std.fs.Reply { info = info }
  if closing then {
    if f.mode == std.fs.READ && q.mode != 0 then return std.fs.Reply { status = std.fs.Invalid }
    if f.mode == std.fs.READ || q.mode == std.fs.DISCARD then {
      f.owner = 0
      return std.fs.Reply { }
    }
    if q.request.client == 0 || q.request.number == 0 then return std.fs.Reply { status = std.fs.Invalid }
    f.owner = 0
    if receipt q.request != 0 then return std.fs.Reply { status = std.fs.Conflict }
    return publish i owner q.request (q.mode == std.fs.SYNC)
  }
  if q.op == std.fs.MAP && f.mode == std.fs.READ then return mapped info
  if q.op != std.fs.GET && q.op != std.fs.PUT then return std.fs.Reply { status = std.fs.Invalid }
  if q.offset < 0 || q.count < 0 || q.count > std.fs.CHUNK then return std.fs.Reply { status = std.fs.Invalid }
  if q.op == std.fs.PUT then {
    if f.mode == std.fs.READ then return std.fs.Reply { status = std.fs.Denied }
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
  if ready == std.fs.Ok && port.payload then {
    let verified = blobs.pin port.blob
    ready = status verified.status
    info = std.fs.FileInfo { blob = port.blob, descriptor = verified.pin.descriptor }
  }
  if !port.acknowledge || send port.tx std.fs.Reply { status = ready } && ready == std.fs.Ok then for message in port.rx {
    var request = message
    var reply = std.fs.Reply { status = ready }
    if port.payload && request.op != std.fs.MAP then reply.status = std.fs.Denied else if ready == std.fs.Ok then {
      if port.payload then reply = mapped info else reply = handle owner request
    }
    if !send port.tx reply then break
  }
  for i in 0..HANDLES { if files[i].owner == owner then files[i].owner = 0 }
  try send done slot
  0
}

fn main = {
  let admin, boot = endpoint Mount
  var m = try recv boot
  var mounted = status (blobs.failure m.error)
  filesystem = m.filesystem
  nextid = m.first
  lastid = m.last
  epoch = m.epoch
  if let archive = m.archive then {
    let r = recordmount archive
    if r == 0 then mounted = restore () else mounted = status (blobs.failure r)
  }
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
