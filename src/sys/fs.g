-- Each root attachment introduces a private request/reply pair. A worker
-- owns its handles until that pair closes. Dispatch has no suspension point
-- between checking the base and installing the complete publication.
const SESSIONS int = 8

const HANDLES int = 16
const STAGE_BYTES int = 524288

-- Whole-body Memory calls retain their existing allocation bound.
const MAP_MAX int = 536870848

type Mount = rec
  archive opt cap Space,
  root rchan std.fs.Attach,
  filesystem arr 16 byte,
  epoch std.fs.Epoch,
  first int,
  last int,
  error int,
  copydomain std.fs.Digest,
  provider opt wchan transfer.Open,
  source opt rchan std.fs.Attach,
  websend opt wchan arr byte,
  webrecv opt rchan arr byte,
  notices opt rchan std.vault.FsNotice

type HashState = enum#byte Idle#0 | Hashing#1 | Retired#2

type Handle = rec
  hashstate HashState,
  owner int,
  token std.fs.Token,
  node int,
  parent int,
  generation int,
  membership std.fs.Digest,
  expected std.fs.Token,
  target int,
  targetstatus std.fs.Status,
  prefix tree.Trace,
  chain tree.Trace,
  fields u64,
  alias opt std.fs.FileRef,
  kind buffer 255 byte,
  mode int,
  path buffer std.fs.PATH_MAX byte,
  size int,
  cursor int,
  spilled bool,
  cipherdraft bool,
  writeerror std.fs.Status,
  verified bool,
  headsready bool,
  reservation copies.Reservation

-- The receipt belongs to the File ID of the admitted grant. Replay rebuilds
-- the revision chain from the publication.
type Saved = rec
  info std.fs.FileInfo,
  request std.fs.RequestId,
  grant int,
  op int,
  stamp std.fs.Token,
  session int,
  closed std.fs.Token,
  sync bool,
  savepin bool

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

-- A locally founded archive starts with its permanent format marker.
-- Generation numbers inside signed records and receipts still start at one.
global journalbase int

fn physicalkey slot int -> std.fs.Digest = {
  var b = arr 16 byte
  store b 0 (load u64 "GRDNFIL1" 0)
  store b 8 slot
  sha256 b
}

fn key generation int -> std.fs.Digest = physicalkey (journalbase + generation)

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
    files[i] = Handle { owner = owner, token = std.fs.Token { epoch, serial }, node = node, target = node, mode = mode, generation = generation, membership = epocharchive.selected.head }
    return i
  }
  -1
}

-- Read results select the target's pinned body; the token also retains the
-- named physical entry for binding operations. EDIT_INFO may open a dangling
-- or inaccessible final reference so the caller can detach its own alias.
fn selected f ref Handle -> std.fs.Reply = {
  use std.fs
  if f.targetstatus != fs.Ok then return fs.Reply { status = f.targetstatus }
  var info = fs.FileInfo { }
  if f.target >= 0 then info = tree.infoat f.target f.generation
  if f.target != f.node then info.alias = Some fs.FileRef { info.filesystem, info.file }
  fs.Reply { info = info }
}

fn opened owner int, scope int, node int, mode int, expected std.fs.Token, prefix ref tree.Trace, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs
  if node < 0 && (mode == fs.READ || mode == fs.EDIT_INFO) then return fs.Reply { status = fs.Missing }
  if node >= 0 && mode == fs.WRITE + fs.EXCLUSIVE then return fs.Reply { status = fs.Occupied }
  var chain = copy prefix
  var target = node
  var targetstatus = fs.Ok
  if node >= 0 then {
    let followed, end = tree.follow scope node history.len chain
    targetstatus = followed
    target = end
    if followed != fs.Ok && mode != fs.EDIT_INFO then return fs.Reply { status = followed }
  }
  let i = issue owner node mode history.len
  if i < 0 then return fs.Reply { status = fs.Full }
  let f = ref files[i]
  f.prefix = copy prefix
  f.chain = chain
  f.target = target
  f.targetstatus = targetstatus
  f.expected = expected
  var reply = selected f
  if mode == fs.EDIT_INFO then {
    reply.status = fs.Ok
    reply.info = tree.infoat node history.len
  }
  if !fs.same expected (fs.any ()) && (node < 0 || !fs.same expected reply.info.revision && (mode != fs.EDIT_INFO || target < 0 || !fs.same expected (tree.infoat target history.len).revision)) then reply.status = fs.Conflict
  if reply.status == fs.Ok && mode != fs.EDIT_INFO && fs.hasblob reply.info then reply.status = verifybody i reply.info.blob gate tree.nodes[scope].id false
  if epocharchive.fence != fs.Ok then reply.status = if mode == fs.READ then epocharchive.fence else fs.Conflict
  if reply.status != fs.Ok then f.owner = 0 else reply.file = f.token
  reply
}

-- A lazy iterator handle has the same verification and retirement rules as OPEN.
-- An open or a read checks the descriptor: the payload's digest was checked
-- when the blob was sealed, imported or fetched, and the store checks each
-- block where it is read. A durable receipt hashes the whole body first.
fn verifybody i int, id std.fs.Digest, gate ref membership.journal.Gate, grant int, whole bool -> std.fs.Status = {
  let f = ref files[i]
  f.hashstate = Hashing
  let checked = if whole then blobs.openpin id (ref f.hashstate) else blobs.descriptor id id
  var result = status checked.status
  if checked.status == blobs.Unavailable && membership.journal.current.pinned && f.hashstate != Retired then result = membership.journal.fetchbody gate grant f.token
  let retired = f.hashstate == Retired
  f.hashstate = Idle
  if retired then {
    let _ = release i
    return std.fs.Denied
  }
  f.verified = result == std.fs.Ok
  result
}

fn openfile owner int, scope int, parent int, q ref std.fs.Request, path str, trace ref tree.Trace, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs
  if q.mode != fs.READ && q.mode != fs.WRITE && q.mode != fs.WRITE + fs.EXCLUSIVE && q.mode != fs.EDIT_INFO then return fs.Reply { status = fs.Invalid }
  let access, anchor, node, start = tree.walk scope parent path trace
  if access != fs.Ok then return fs.Reply { status = access }
  var r = opened owner scope node q.mode q.expected trace gate
  if r.status == fs.Ok && q.mode != fs.READ then {
    let f = ref files[slot owner r.file]
    f.parent = anchor
    for b in path[start..path.len] { push f.path b }
    if q.mode != fs.EDIT_INFO then f.fields = archive.BODY
  }
  r
}

-- At every mutation recheck the original grant along the path and alias
-- chain. Binding edits (including clearing a broken alias) stop at its name.
fn current scope int, f ref Handle, physical bool -> std.fs.Status = {
  use std.fs
  let prefix = tree.checktrace scope f.prefix f.generation
  if prefix != fs.Ok then return prefix
  let named = tree.access scope (if f.node < 0 then f.parent else f.node)
  if named != fs.Ok || physical then return named
  if f.targetstatus != fs.Ok then return f.targetstatus
  let chain = tree.checktrace scope f.chain f.generation
  if chain != fs.Ok || f.target < 0 then return chain
  if tree.nodes[f.target].aliasversion > f.generation then return fs.Conflict
  tree.access scope f.target
}

fn setmetadata scope int, f ref Handle, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if f.mode == fs.READ then return fs.Reply { status = fs.Denied }
  if q.mode != 0 && q.mode != 1 then return fs.Reply { status = fs.Invalid }
  let binding = q.mode == 1
  let allowed = current scope f binding
  if allowed != fs.Ok then return fs.Reply { status = allowed }
  if binding then {
    if q.path.len != 0 || q.offset < 0 || f.mode != fs.EDIT_INFO && (f.mode != fs.WRITE + fs.EXCLUSIVE || q.offset == 0) || f.size != 0 || f.fields & archive.KIND != 0 then return fs.Reply { status = fs.Invalid }
    if f.node >= 0 && q.offset != 0 && tree.visible tree.nodes[f.node].child history.len != 0 then return fs.Reply { status = fs.Occupied }
    var to = fs.FileInfo { }.alias
    if q.offset != 0 then to = Some fs.FileRef { q.filesystem, q.offset } else {
      let zero = arr 16 byte
      if !blobs.same zero q.filesystem then return fs.Reply { status = fs.Invalid }
    }
    let status = archive.targetaccess scope to
    if status != fs.Ok then return fs.Reply { status = status }
    f.fields = archive.ALIAS
    f.alias = to
  } else {
    if f.fields == archive.ALIAS || q.path.len > 255 || !resolver.names.utf8 q.path then return fs.Reply { status = fs.Invalid }
    f.fields = f.fields | archive.KIND
    trim f.kind
    for b in q.path { push f.kind b }
  }
  fs.Reply { }
}

-- Small writes share the handle's bounded inline buffer. Spill the prefix
-- once, then address the private extents directly, including overwrites.
fn writeat i int, offset int, bytes str -> std.fs.Reply = {
  use std.fs
  let f = ref files[i]
  if f.writeerror != fs.Ok then return fs.Reply { status = f.writeerror }
  if bytes.len == 0 then return fs.Reply { }
  if offset > blobs.CAPACITY - blobs.HEADER - bytes.len then return fs.Reply { status = fs.Full }
  let end = offset + bytes.len
  if !f.spilled && end <= STAGE_BYTES then {
    for p in f.size..offset { stages[i][p] = 0 }
    for p in 0..bytes.len { stages[i][offset + p] = bytes[p] }
  } else {
    var code = 0
    if !f.spilled then {
      f.spilled = true
      if f.size != 0 then code = recordedit i blobs.HEADER stages[i][0..f.size]
    }
    if code >= 0 then code = recordedit i (blobs.HEADER + offset) bytes
    if code < 0 then {
      f.writeerror = status (blobs.failure code)
      return fs.Reply { status = f.writeerror }
    }
  }
  if end > f.size then f.size = end
  fs.Reply { count = bytes.len }
}

global putwindow arr std.fs.WINDOW byte

-- Cloned Memory gifts are short-lived. Copy each window before changing the
-- draft so a rejected gift leaves the file untouched.
fn putmemory i int, offset int, mem cap Memory, count int -> std.fs.Reply = {
  var p = 0
  while p < count {
    let end = if count - p > blobs.CHUNK then p + blobs.CHUNK else count
    if !memread mem p putwindow[p..end] then return std.fs.Reply { status = std.fs.Denied }
    p = end
  }
  writeat i offset putwindow[0..count]
}

fn release i int -> std.fs.Status = {
  let code = if files[i].spilled then recordadopt i 0 else 0
  let cipher = if files[i].cipherdraft then recordadopt (privateblob.SEAL_SLOT + i) 0 else 0
  files[i].owner = 0
  if code < 0 then status (blobs.failure code) else if cipher < 0 then status (blobs.failure cipher) else std.fs.Ok
}

fn sealstage i int, info ref std.fs.FileInfo, sync bool, now int, preparation blobs.Preparation -> std.fs.Status = {
  use std.fs
  let f = ref files[i]
  if f.writeerror != fs.Ok then return f.writeerror
  if preparation.retained then {
    let code = recordadopt i 0
    if code < 0 then return status (blobs.failure code)
    f.spilled = false
    let p = try preparation.pin
    info.blob = p.id
    info.descriptor = p.descriptor
    return fs.Ok
  }
  if f.spilled then {
    let adopted = blobs.adopt i f.size
    if adopted != blobs.Ok then return status adopted
    f.spilled = false
  } else {
    let start = blobs.begin f.size
    if start != blobs.Ok then return status start
    var pos = 0
    while pos < f.size {
      let end = if f.size - pos > blobs.CHUNK then pos + blobs.CHUNK else f.size
      let wrote = blobs.append stages[i][pos..end]
      if wrote != blobs.Ok then {
        blobs.discardstage sync
        return status wrote
      }
      pos = end
    }
  }
  let sealed = if let p = preparation.pin then blobs.install p sync else {
    let created = if fs.hasblob (copy info) then load int info.descriptor 16 else now
    if epocharchive.active () then blobs.finishchecked created now sync info.blob else blobs.finish created now sync
  }
  if sealed.status != blobs.Ok then {
    blobs.discardstage sync
    return status sealed.status
  }
  info.blob = sealed.pin.id
  info.descriptor = sealed.pin.descriptor
  fs.Ok
}

-- Validate the current namespace and choose the metadata and IDs for publication.
fn checkclose scope int, f ref Handle, info ref std.fs.FileInfo, first ref int -> std.fs.Status = {
  use std.fs
  if epocharchive.fence != fs.Ok || !blobs.same f.membership epocharchive.selected.head then return fs.Conflict
  let physical = f.fields == archive.ALIAS || f.fields == 0
  let access = current scope f physical
  if access == fs.Missing then return fs.Conflict
  if access != fs.Ok then return access
  let node = if physical then f.node else f.target
  if node >= 0 then {
    let n = ref tree.nodes[node]
    let conditional = !fs.same f.expected (fs.any ())
    info = tree.infoat node history.len
    if conditional && !fs.same f.expected info.revision || n.content > f.generation then return fs.Conflict
    if f.fields == archive.ALIAS then if let _ = f.alias then {
      if tree.visible n.child history.len != 0 then return fs.Occupied
    }
    if node != 0 then {
      let binding = ref tree.bindings[n.binding]
      f.parent = binding.parent
      trim f.path
      for c in binding.name { push f.path c }
    }
  } else {
    if tree.nodes[f.parent].aliasversion > f.generation then return fs.Conflict
    let anchor, child, _ = tree.locate f.parent f.path
    if f.mode == fs.WRITE + fs.EXCLUSIVE && child >= 0 then return fs.Occupied
    if anchor != f.parent || child >= 0 then return fs.Conflict
    let count = tree.components f.path
    if count > tree.NODES - tree.nodes.len || nextid < 2 || nextid > lastid || count - 1 > lastid - nextid then return fs.Full
    first = nextid
    info.file = nextid + (count - 1)
  }
  if history.len == GENERATIONS then return fs.Full
  if f.fields == archive.ALIAS then {
    let allowed = archive.targetaccess scope f.alias
    if allowed != fs.Ok then return allowed
    info.alias = f.alias
  }
  if f.fields & archive.KIND != 0 then info.kind = f.kind
  fs.Ok
}

fn publish i int, owner int, scope int, id std.fs.RequestId, flags int, body str, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs membership.journal
  let f = ref files[i]
  if f.writeerror != fs.Ok then return fs.Reply { status = f.writeerror }
  let sync = flags == fs.SYNC || flags == fs.SYNC_SAVE
  var info = fs.FileInfo { filesystem = filesystem }
  var first = 0
  let allowed = checkclose scope f info first
  if allowed != fs.Ok then return fs.Reply { status = allowed }
  if body.len != 0 then {
    let copied = writeat i 0 body
    if copied.status != fs.Ok then return copied
  }
  let bodywrite = f.fields & archive.BODY != 0
  var now = 0
  if bodywrite then {
    if epocharchive.active () && !journal.current.pinned then {
      if let t = epocharchive.savetime tree.nodes[scope].id info.file then now = t else return fs.Reply { status = fs.Denied }
    } else now = walltime ()
  }
  let created = if fs.hasblob info then load int info.descriptor 16 else now
  var preparation = blobs.Preparation { }
  if f.spilled && (f.size > blobs.EXTENT || epocharchive.active ()) then {
    f.hashstate = Hashing
    let checked, exists = blobs.prepare i f.size created now (ref f.hashstate)
    let retired = f.hashstate == Retired
    f.hashstate = Idle
    if retired then return fs.Reply { status = fs.Denied }
    if checked.status != blobs.Ok then return fs.Reply { status = status checked.status }
    preparation = blobs.Preparation { Some checked.pin, exists }
    if receipt tree.nodes[scope].id id != 0 then return fs.Reply { status = fs.Conflict }
    let fresh = checkclose scope f info first
    if fresh != fs.Ok then return fs.Reply { status = fresh }
  }
  if bodywrite then {
    if epocharchive.active () then {
      if let p = preparation.pin then info.descriptor = p.descriptor else info.descriptor = fs.blobinfo f.size created now (sha256 stages[i][0..f.size])
      info.blob = sha256 info.descriptor
    } else {
      let sealed = sealstage i info sync now preparation
      if sealed != fs.Ok then return fs.Reply { status = sealed }
    }
  }
  if journal.current.pinned then {
    let grant = tree.nodes[scope].id
    let closing = journal.Closing { f.token, id, flags, info.descriptor, preparation.retained, gate.selection, None }
    let written = journal.close gate grant closing
    if written != fs.Ok then return fs.Reply { status = written }
    let kept = receipt grant id
    if kept == 0 then return fs.Reply { status = fs.Damaged }
    return fs.Reply { info = history[kept - 1].info }
  }
  finishclose i info first owner scope id flags sync now preparation
}

-- Sealing can yield. Build the publication command in the serialized part
-- so a suspended session never reserves a data stack for it.
fn finishclose i int, selected std.fs.FileInfo, first int, owner int, scope int, id std.fs.RequestId, flags int, sync bool, now int, preparation blobs.Preparation -> std.fs.Reply = {
  use std.fs
  let f = ref files[i]
  var info = selected
  info.revision = fs.Token { epoch, u64 (history.len + 1) }
  var saved = Saved { info = info, request = id, grant = tree.nodes[scope].id, session = owner, closed = f.token, sync = sync, savepin = flags == fs.SYNC_SAVE }
  var command = publication.closecmd f.parent f.path first f.fields saved
  let result = if epocharchive.active () then {
    let allowed = epocharchive.authorize command saved
    if allowed != fs.Ok then return fs.Reply { status = allowed }
    if f.fields & archive.BODY != 0 then {
      let sealed = sealstage i info sync now preparation
      if sealed != fs.Ok then return fs.Reply { status = sealed }
    }
    epocharchive.install saved true
  } else publication.local command saved true sync
  if result != fs.Ok then return fs.Reply { status = result }
  fs.Reply { info = saved.info }
}

-- A whole body is the client's to map: a capability to the record's own
-- Space, with the size that names its placement, and no byte read here.
fn mapbody info std.fs.FileInfo -> std.fs.Reply = {
  use std.fs
  let n = load int info.descriptor 8
  if n < 0 || n > blobs.CAPACITY - blobs.HEADER then return fs.Reply { status = fs.Damaged }
  if n == 0 then return fs.Reply { info = info }
  let size, space = recordgrant info.blob
  if let body = space then {
    if size != n + blobs.HEADER && size != -(n + blobs.HEADER) then return fs.Reply { status = fs.Damaged }
    return fs.Reply { info = info, count = size, space = Some body }
  }
  fs.Reply { status = status (blobs.failure size) }
}

-- Every read fills this scratch before the same worker copies it into
-- its own Memory. There is no suspension point between those operations.
global mapchunk arr blobs.CHUNK byte

fn mapbytes owner int, info std.fs.FileInfo, offset int, count int -> std.fs.Reply = {
  use std.fs
  let n = load int info.descriptor 8
  if n < 0 || n > blobs.CAPACITY - blobs.HEADER then return fs.Reply { status = fs.Damaged }
  if count < 0 || count > fs.WINDOW || offset < 0 || count == 0 && offset != 0 then return fs.Reply { status = fs.Invalid }
  if count == 0 && n > MAP_MAX then return fs.Reply { status = fs.Full }
  if count > 0 && offset >= n then return fs.Reply { info = info }
  let size = if count == 0 || count > n - offset then n - offset else count
  let pages = if size == 0 then 1 else (size + 4095) / 4096
  if let mem = memcreate (pages * 4096) then {
    var pin = blobs.Pin { info.blob, info.descriptor }
    let lease = leaseindex owner
    var p = 0
    while p < size {
      let end = if size - p > blobs.CHUNK then p + blobs.CHUNK else size
      let read = blobs.read pin (offset + p) mapchunk[0..end - p]
      if read != blobs.Ok then return fs.Reply { status = status read }
      if !memwrite mem p mapchunk[0..end - p] then return fs.Reply { status = fs.Full }
      p = end
      if p < size && p % fs.WINDOW == 0 then {
        yield ()
        if lease >= 0 && leases[lease].phase == Retired then return fs.Reply { status = fs.Denied }
      }
    }
    return fs.Reply { info = info, count = (if count == 0 then 0 else size), memory = Some (clone mem) }
  }
  fs.Reply { status = fs.Full }
}

fn nextentry owner int, scope int, slot int, iterator ref Handle -> std.fs.Reply = {
  use std.fs
  var binding = 0
  if iterator.mode == fs.REFS then {
    if iterator.cursor == backlinks.snapshots[slot].len then return fs.Reply { status = fs.End }
    binding = backlinks.snapshots[slot][iterator.cursor]
  } else {
    binding = tree.visible iterator.cursor iterator.generation
    if binding == 0 then return fs.Reply { status = fs.End }
  }
  let entry = ref tree.bindings[binding]
  let node = entry.node
  let i = issue owner node fs.READ iterator.generation
  if i < 0 then return fs.Reply { status = fs.Full }
  let f = ref files[i]
  f.prefix = iterator.chain
  f.chain = iterator.chain
  let allowed, target = tree.follow scope node iterator.generation (ref f.chain)
  f.target = target
  f.targetstatus = allowed
  var info = tree.infoat node iterator.generation
  if tree.visible tree.nodes[node].child iterator.generation == 0 then if let to = info.alias then info = fs.FileInfo { filesystem = filesystem, file = info.file, revision = info.revision, alias = Some to }
  var reply = fs.Reply { file = f.token, info = info }
  if iterator.mode != fs.REFS || node != iterator.node then {
    reply.parent = tree.nodes[entry.parent].id
    reply.count = entry.name.len
    for j in 0..entry.name.len { reply.data[j] = entry.name[j] }
  }
  iterator.cursor = if iterator.mode == fs.REFS then iterator.cursor + 1 else entry.sibling
  reply
}

fn parentnode owner int, scope int, token std.fs.Token, trace ref tree.Trace -> std.fs.Status, int = {
  use std.fs
  var node = scope
  if !fs.same token (fs.any ()) then {
    let i = slot owner token
    if i < 0 then return fs.Stale, -1
    if files[i].mode != fs.READ then return fs.Invalid, -1
    let f = ref files[i]
    let allowed = current scope f true
    if allowed != fs.Ok then return allowed, -1
    trace = f.prefix
    node = f.node
  }
  let allowed = tree.access scope node
  if allowed != fs.Ok then return allowed, -1
  return tree.follow scope node history.len trace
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
  let source = current scope (ref files[i]) true
  if source != fs.Ok then return fs.Reply { status = source }
  let node = files[i].node
  var parent = -1
  var occupied = -1
  var start = 0
  if q.op == fs.MOVE then {
    if fs.same q.destination (fs.any ()) then return fs.Reply { status = fs.Invalid }
    var trace = tree.emptytrace ()
    let access, base = parentnode owner scope q.destination trace
    if access != fs.Ok then return fs.Reply { status = access }
    let followed, p, child, pos = tree.walk scope base path trace
    if followed != fs.Ok then return fs.Reply { status = followed }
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
  var command = publication.bindingcmd stamp node parent name occupied q.mode
  let committed = publication.local command saved true true
  if committed != fs.Ok then return fs.Reply { status = committed }
  fs.Reply { info = saved.info }
}

fn writable owner int, q ref std.fs.Request -> bool = {
  use std.fs
  let op = q.op
  if op == fs.OPEN then return q.mode != fs.READ
  if op == fs.LOOKUP then return q.mode != 0
  if op == fs.CLOSE then {
    if q.mode == fs.DISCARD then return false
    if q.mode != 0 then return true
    let i = slot owner q.file
    if i < 0 then return true
    let mode = files[i].mode
    return mode != fs.READ && mode != fs.REFS && mode != fs.LIST
  }
  if op == fs.RECOVER || op == fs.VERIFY_SAVE then return false
  if op == fs.GET || op == fs.INFO || op == fs.MAP || op == fs.LIST || op == fs.NEXT || op == fs.PATH_PREFIX || op == fs.HEAD || op == fs.REFS || op == fs.GRANT_INFO || op == fs.RETAIN || op == fs.RETAINED_MAP || op == fs.COPY_EXPORT then return false
  true
}

fn handle owner int, root int, resolved ref int, q ref std.fs.Request, prefix str, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs membership.journal
  if epocharchive.fence != fs.Ok then {
    if q.op == fs.OPEN || q.op == fs.LOOKUP then return fs.Reply { status = (if q.mode == fs.WRITE || q.mode == fs.EDIT_INFO || q.mode == fs.WRITE + fs.EXCLUSIVE then fs.Conflict else epocharchive.fence) }
    if q.op == fs.PUT || q.op == fs.SETINFO || q.op == fs.MOVE || q.op == fs.DELETE || q.op == fs.COPY || q.op == fs.COPY_PREPARE || q.op == fs.COPY_IMPORT then return fs.Reply { status = fs.Conflict }
    if q.op == fs.LIST || q.op == fs.REFS || q.op == fs.COPY_EXPORT || q.op == fs.GRANT_INFO || q.op == fs.RETAIN then return fs.Reply { status = epocharchive.fence }
  }
  if copy resolved < 0 then {
    let access = resolvescope root resolved
    if access != fs.Ok then return fs.Reply { status = access }
  }
  let scope = copy resolved
  var path = buffer fs.PATH_MAX byte
  if q.op == fs.OPEN || q.op == fs.MOVE || q.op == fs.COPY || q.op == fs.COPY_PREPARE then {
    if q.path.len < 1 || q.path.len > fs.PART then return fs.Reply { status = fs.Invalid }
    for b in prefix { push path b }
    for b in q.path { push path b }
    if tree.components path == 0 then return fs.Reply { status = fs.Invalid }
  }
  if q.op == fs.COPY || q.op == fs.COPY_PREPARE then return copies.start owner scope q path
  if q.op == fs.COPY_EXPORT then return copytransfer.snapshot owner scope q gate
  if q.op == fs.COPY_IMPORT then return copytransfer.receive owner scope q gate
  if q.op == fs.DELETE && journal.current.pinned then {
    if q.mode != 0 || q.request.client == 0 || q.request.number == 0 then return fs.Reply { status = fs.Invalid }
    let grant = tree.nodes[scope].id
    let removed = journal.remove gate grant q.file q.request
    if removed != fs.Ok then return fs.Reply { status = removed }
    let kept = receipt grant q.request
    if kept == 0 then return fs.Reply { status = fs.Damaged }
    return fs.Reply { info = history[kept - 1].info }
  }
  if q.op == fs.MOVE || q.op == fs.DELETE then return mutate owner scope q path
  if q.op == fs.OPEN || q.op == fs.LIST then {
    var trace = tree.emptytrace ()
    let access, parent = parentnode owner scope q.file trace
    if access != fs.Ok then return fs.Reply { status = access }
    if q.op == fs.OPEN then return openfile owner scope parent q path trace gate
    let i = issue owner parent fs.LIST history.len
    if i < 0 then return fs.Reply { status = fs.Full }
    files[i].chain = trace
    files[i].cursor = tree.nodes[parent].child
    return fs.Reply { file = files[i].token }
  }
  if q.op == fs.REFS then {
    if q.mode != 0 || q.count != 32 then return fs.Reply { status = fs.Invalid }
    let access = tree.access 0 scope
    if access != fs.Ok then return fs.Reply { status = access }
    let i = issue owner scope fs.REFS history.len
    if i < 0 then return fs.Reply { status = fs.Full }
    let blob = try decode fs.Digest q.data[0..32]
    backlinks.collect i scope blob
    return fs.Reply { file = files[i].token }
  }
  if q.op == fs.LOOKUP then {
    if q.offset <= 0 then return fs.Reply { status = fs.Invalid }
    let node = tree.byid q.offset
    if tree.access scope node != fs.Ok then return fs.Reply { status = fs.Missing }
    var trace = tree.emptytrace ()
    if q.mode == 0 then return opened owner scope node fs.READ (fs.any ()) trace gate
    if q.mode != fs.WRITE || fs.same q.expected (fs.any ()) then return fs.Reply { status = fs.Invalid }
    if !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.Missing }
    let r = opened owner scope node fs.WRITE q.expected trace gate
    if r.status == fs.Ok then {
      let f = ref files[slot owner r.file]
      if f.target != node then {
        f.owner = 0
        return fs.Reply { status = fs.Conflict }
      }
      f.fields = archive.BODY
    }
    return r
  }
  let grant = tree.nodes[scope].id
  let closing = q.op == fs.CLOSE
  if closing && q.mode != 0 && q.mode != fs.SYNC && q.mode != fs.SYNC_SAVE && q.mode != fs.DISCARD then return fs.Reply { status = fs.Invalid }
  if q.op == fs.GRANT_INFO || q.op == fs.RETAINED_MAP then {
    if tree.access 0 scope != fs.Ok then return fs.Reply { status = fs.Denied }
    if q.op == fs.GRANT_INFO then return fs.Reply { info = fs.FileInfo { filesystem = filesystem, file = grant } }
    return assets.mappin owner grant q
  }
  if q.op == fs.RECOVER || q.op == fs.VERIFY_SAVE || q.op == fs.RELEASE_SAVE || q.op == fs.COMPLETE_SAVE then {
    if tree.access 0 scope != fs.Ok then return fs.Reply { status = fs.Denied }
    if q.op == fs.RELEASE_SAVE then {
      if q.request.client == 0 || q.request.number == 0 then return fs.Reply { status = fs.Invalid }
      return fs.Reply { status = assets.marker (assets.releasekey grant q.request) "GRDNSRL1" }
    }
    let saved = receipt grant q.request
    if saved == 0 then return fs.Reply { status = fs.Missing }
    if q.op == fs.RECOVER then return fs.Reply { info = history[saved - 1].info }
    return assets.savedpin owner history[saved - 1] q.op
  }
  let i = slot owner q.file
  if i < 0 then {
    if closing && q.mode != fs.DISCARD then {
      let saved = receipt grant q.request
      if saved != 0 then {
        let past = history[saved - 1]
        if past.session == owner && fs.same q.file past.closed then {
          if past.savepin != (q.mode == fs.SYNC_SAVE) || past.sync != (q.mode == fs.SYNC || q.mode == fs.SYNC_SAVE) then return fs.Reply { status = fs.Invalid }
          return fs.Reply { info = past.info }
        }
      }
    }
    return fs.Reply { status = fs.Stale }
  }
  let f = ref files[i]
  if closing && (f.mode == fs.READ || f.fields & archive.BODY == 0 || q.mode == fs.DISCARD) then {
    if q.memory then return fs.Reply { status = fs.Invalid }
    if q.count != 0 then return fs.Reply { status = fs.Invalid }
  }
  if f.mode == fs.COPY_PREPARE then {
    if !closing || q.mode != fs.DISCARD then return fs.Reply { status = fs.Invalid }
    f.owner = 0
    return fs.Reply { }
  }
  if f.mode == fs.LIST || f.mode == fs.REFS then {
    if q.op == fs.NEXT then return nextentry owner scope i f
    if !closing || q.mode != 0 then return fs.Reply { status = fs.Invalid }
    f.owner = 0
    return fs.Reply { }
  }
  if q.op == fs.SETINFO then return setmetadata scope f q
  let selection = selected f
  let info = selection.info
  if q.op == fs.INFO then return fs.Reply { status = selection.status, info = info }
  if q.op == fs.HEAD then {
    if f.mode != fs.READ || q.offset < 0 then return fs.Reply { status = fs.Invalid }
    if selection.status != fs.Ok then return fs.Reply { status = selection.status }
    if !f.headsready then {
      projection.pin i f.target f.generation
      f.headsready = true
    }
    if q.offset >= projection.pinned[i].len then return fs.Reply { status = fs.End }
    let head = projection.pinned[i][q.offset]
    var alt = info
    alt.revision = head.stamp
    alt.descriptor = head.descriptor
    alt.blob = sha256 alt.descriptor
    return fs.Reply { info = alt }
  }
  if q.op == fs.RETAIN then {
    if f.mode != fs.READ then return fs.Reply { status = fs.Denied }
    let access = current scope f false
    if access != fs.Ok then return fs.Reply { status = access }
    if selection.status != fs.Ok then return fs.Reply { status = selection.status }
    if !fs.hasblob info then return fs.Reply { status = fs.Missing }
    let checked = verifybody i info.blob gate grant true
    if checked != fs.Ok then return fs.Reply { status = checked }
    if journal.current.pinned then {
      let live = journal.check gate grant false false
      if live != fs.Ok then return fs.Reply { status = live }
      if !authorized owner || slot owner q.file != i then return fs.Reply { status = fs.Denied }
    }
    if epocharchive.fence != fs.Ok then return fs.Reply { status = epocharchive.fence }
    let fresh = current scope f false
    if fresh != fs.Ok then return fs.Reply { status = fresh }
    return fs.Reply { status = assets.marker (assets.pinkey grant info.file info.blob) "GRDNAPN1", info = info }
  }
  if closing then {
    if f.mode == fs.READ && q.mode != 0 then return fs.Reply { status = fs.Invalid }
    if f.mode == fs.READ || q.mode == fs.DISCARD then { return fs.Reply { status = release i } }
    if q.request.client == 0 || q.request.number == 0 then return fs.Reply { status = fs.Invalid }
    if q.mode == fs.SYNC_SAVE && f.fields != archive.BODY then return fs.Reply { status = fs.Invalid }
    if receipt grant q.request != 0 then {
      let _ = release i
      return fs.Reply { status = fs.Conflict }
    }
    var reply = fs.Reply { }
    if let full = q.memory then {
      if f.fields & archive.BODY == 0 || f.size != 0 || q.count < 0 || q.count > MAP_MAX then return fs.Reply { status = fs.Invalid }
      if let body = map full then {
        if q.count > body.len then return fs.Reply { status = fs.Invalid }
        reply = publish i owner scope q.request q.mode body[0..q.count] gate
      } else reply.status = fs.Full
    } else {
      if q.count != 0 then return fs.Reply { status = fs.Invalid }
      reply = publish i owner scope q.request q.mode "" gate
    }
    if slot owner q.file == i then { let _ = release i }
    return reply
  }
  if (q.op == fs.GET || q.op == fs.MAP) && f.mode == fs.READ then {
    if selection.status != fs.Ok then return fs.Reply { status = selection.status }
    if q.op == fs.MAP && !fs.hasblob info then return fs.Reply { status = fs.Missing }
    if !f.verified && fs.hasblob info then {
      let checked = verifybody i info.blob gate grant false
      if checked != fs.Ok then return fs.Reply { status = checked }
    }
    if q.op == fs.MAP && q.offset == 0 && q.count == 0 then return mapbody info
    if q.op == fs.MAP then return mapbytes owner info q.offset q.count
  }
  if q.op != fs.GET && q.op != fs.PUT then return fs.Reply { status = fs.Invalid }
  if q.offset < 0 || q.count < 0 then return fs.Reply { status = fs.Invalid }
  if q.op == fs.PUT then {
    if f.mode == fs.READ || f.mode == fs.EDIT_INFO then return fs.Reply { status = fs.Denied }
    if f.fields == archive.ALIAS then return fs.Reply { status = fs.Invalid }
    let access = current scope f false
    if access != fs.Ok then return fs.Reply { status = access }
    if q.offset > 9223372036854775807 - q.count then return fs.Reply { status = fs.Invalid }
    if let mem = q.memory then {
      let size = memsize mem
      if q.count > size || size > fs.WINDOW then return fs.Reply { status = fs.Invalid }
      return putmemory i q.offset mem q.count
    }
    if q.count > fs.CHUNK then return fs.Reply { status = fs.Invalid }
    return writeat i q.offset q.data[0..q.count]
  }
  if q.count > fs.CHUNK then return fs.Reply { status = fs.Invalid }
  if f.mode != fs.READ then return fs.Reply { status = fs.Denied }
  let size = load int info.descriptor 8
  if q.offset >= size then return fs.Reply { }
  var r = fs.Reply { count = (if q.count < size - q.offset then q.count else size - q.offset) }
  var pin = blobs.Pin { info.blob, info.descriptor }
  r.status = status (blobs.read pin q.offset r.data[0..r.count])
  if r.status != fs.Ok then r.count = 0
  r
}

fn resolvescope id int, scope ref int -> std.fs.Status = {
  if epocharchive.fence != std.fs.Ok && id != 1 then return epocharchive.fence
  let node = tree.byid id
  let status = tree.access 0 node
  if status == std.fs.Ok then scope = node
  status
}

fn releasehandles owner int = {
  for i in 0..HANDLES {
    let f = ref files[i]
    if f.owner == owner then {
      if f.hashstate == Idle then { let _ = release i } else f.hashstate = Retired
    }
  }
}

-- Source can receive public receipts while its private subtree is waiting.
-- Source can reacquire its configured subtree for a fresh private lookup.
fn serve slot int, owner int, a std.fs.Attach, mounted std.fs.Status, dest shared.Client, custody membership.journal.Gate, source bool, done wchan int -> int = {
  use std.fs membership.journal
  var provider = dest
  var keeper = custody
  if let work = provider.out then {
    keeper.transfer.out = Some (clone work)
    provider.out = Some work
  }
  var port = a
  var ready = mounted
  var info = fs.FileInfo { }
  var scope = -1
  if ready == fs.Ok && !source then ready = journal.check keeper port.scope port.payload false
  if ready == fs.Ok && !port.payload && !source then ready = resolvescope port.scope scope
  if ready == fs.Ok && port.payload then {
    let found = blobs.descriptor port.blob port.blob
    ready = status found.status
    info = fs.FileInfo { blob = port.blob, descriptor = found.pin.descriptor }
  }
  var prefix = buffer fs.PART byte
  let admission = if source then mounted else ready
  if !port.acknowledge || send port.tx fs.Reply { status = admission } && admission == fs.Ok then for var request in port.rx {
    var reply = fs.Reply { status = ready }
    if prefix.len != 0 then {
      if request.op != fs.OPEN && request.op != fs.MOVE && request.op != fs.COPY && request.op != fs.COPY_PREPARE then break
    } else if request.op == fs.PATH_PREFIX then {
      if request.path.len != fs.PART then break
      for b in request.path { push prefix b }
      continue
    }
    if mounted == fs.Ok && source && request.op >= fs.SHARE_EXPORT && request.op <= fs.SHARE_MAP then {
      reply = shared.call provider request
    } else if port.payload && request.op != fs.MAP || source && port.scope == 0 then reply.status = fs.Denied else if ready == fs.Ok then {
      let access = journal.check keeper port.scope port.payload (writable owner request)
      if access != fs.Ok then reply.status = access else if keeper.owner == 0 || authorized owner then {
        if port.payload && request.offset == 0 && request.count == 0 then reply = mapbody info else if port.payload then reply = mapbytes owner info request.offset request.count else reply = handle owner port.scope scope request prefix keeper
      }
      if keeper.owner != 0 && !authorized owner then {
        keeper.retired = true
        reply = fs.Reply { status = fs.Denied }
      }
    }
    if keeper.retired && ready == fs.Ok then {
      if source then reply = fs.Reply { status = fs.Stale }
      releasehandles owner
      ready = fs.Denied
    }
    trim prefix
    if !send port.tx reply || keeper.retired then break
  }
  releasehandles owner
  try send done slot
  0
}

fn initialize m ref Mount = {
  filesystem = m.filesystem
  nextid = m.first
  lastid = m.last
  epoch = m.epoch
  copytransfer.domain = m.copydomain
  push tree.nodes tree.Node { id = 1 }
  push tree.bindings tree.Binding { }
  push publication.domains filesystem
  push publication.rows resolver.Row { file = publication.file 1 }
}

type Lease = rec
  owner int,
  bound bool,
  phase HashState,
  source bool,
  selection std.fs.Digest

global leases arr SESSIONS Lease

fn leaseindex owner int -> int = {
  if owner != 0 then for i in 0..SESSIONS { if leases[i].owner == owner then return i }
  -1
}

fn authorized owner int -> bool = {
  let i = leaseindex owner
  i >= 0 && leases[i].phase != Retired
}

-- A retained or saved revision is hashed whole without a file handle.
-- A directly mounted worker without a session table still yields between blocks.
fn sessionpin owner int, id std.fs.Digest -> std.fs.Status, blobs.Pin = {
  var active = Idle
  let slot = leaseindex owner
  let phase = if slot < 0 then ref active else ref leases[slot].phase
  let checked = blobs.openpin id phase
  if copy phase == Retired then return std.fs.Denied, blobs.Pin { }
  status checked.status, checked.pin
}

type Sessions = rec
  watcher opt task int,
  count int,
  workers arr SESSIONS opt task int,
  provider shared.Client,
  gate membership.journal.Gate,
  transferworker opt task int,
  webworker opt task int

-- A worker returns its slot just before exiting. A retired worker keeps
-- counting toward the session limit until its completion arrives.
fn finish table ref Sessions, slot int -> int = {
  assert slot >= 0 && slot < SESSIONS && leases[slot].owner != 0
  leases[slot] = Lease { }
  table.workers[slot] = None
  slot
}

fn sweep table ref Sessions, custody ref membership.journal.Custody = {
  if !membership.journal.current.pinned then return
  var live = false
  if let held = custody.link then {
    var vault = held
    live = membership.journal.identify vault (ref custody.subject)
    custody.link = Some vault
  }
  for i in 0..SESSIONS {
    let lease = leases[i]
    if !lease.bound || lease.phase == Retired || live && blobs.same lease.selection custody.subject.stamp.selection then continue
    leases[i].phase = Retired
    releasehandles lease.owner
    if !lease.source then table.workers[i] = None
  }
}

fn admit table ref Sessions, custody ref membership.journal.Custody, a std.fs.Attach, mounted std.fs.Status, source bool, notify wchan int, retired rchan int = {
  var slot = -1
  for i in 0..SESSIONS {
    if leases[i].owner == 0 then {
      slot = i
      break
    }
  }
  if slot < 0 then {
    sweep table custody
    slot = select {
      recv retired i => finish table i
      default => -1
    }
  }
  if slot >= 0 && table.count < 9223372036854775807 then {
    table.count = table.count + 1
    var dest = shared.Client { }
    if source || membership.journal.current.pinned then if let port = table.provider.out then {
      dest.out = Some (clone port)
      table.provider.out = Some port
    }
    var keeper = membership.journal.Gate { owner = table.count }
    if let gate = table.gate.out then {
      keeper.out = Some (clone gate)
      table.gate.out = Some gate
    }
    leases[slot] = Lease { owner = table.count, source = source }
    table.workers[slot] = Some (spawn coro serve slot table.count a mounted dest keeper source notify)
  } else if a.acknowledge then {
    select {
      send a.tx std.fs.Reply { status = std.fs.Full } => { }
      default => { }
    }
  }
}

-- Forward closure as a final wake so a vault exit also closes idle private sessions.
fn watch notices rchan std.vault.FsNotice, wake wchan bool -> int = {
  for _ in notices { if !send wake true then return 0 }
  let _ = send wake true
  0
}

type Opening = rec port opt std.fs.Attach, source bool

fn sessions m ref Mount, mounted std.fs.Status = {
  use membership.journal std.fs
  if mounted != fs.Ok then print "fs: archive unavailable\n"
  var table = Sessions { }
  var custody = journal.Custody { }
  let wake, changes = channel bool 1
  if let notices = m.notices then if let first = recv notices then {
    var grant = first
    if let tx = grant.out then if let rx = grant.inbox then {
      custody.link = Some (std.vault.link tx rx)
      table.watcher = Some (spawn coro watch notices wake)
    }
  }
  let ask, checks = channel journal.Check
  table.gate.out = Some ask
  let notify, retired = channel int SESSIONS
  let _, idle = channel fs.Attach
  var source = idle
  var transfers = journal.current.pinned
  if let root = m.source then {
    source = root
    transfers = true
  }
  if transfers then {
    let port, work = channel shared.Operation 1
    table.provider.out = Some port
    if let tx = m.websend then if let rx = m.webrecv then {
      let opens, requests = channel transfer.Open 1
      table.webworker = Some (spawn coro webread.serve requests tx rx)
      m.provider = Some opens
    }
    table.transferworker = Some (spawn coro shared.worker work shared.Provider { m.provider })
  }
  loop {
    var opening = Opening { }
    select {
      recv changes _ => sweep table custody
      recv retired i => { let _ = finish table i }
      recv m.root a => { opening.port = Some a }
      recv source a => {
        opening.source = true
        opening.port = Some a
      }
      recv checks request => {
        let owner = request.owner
        if mounted == fs.Ok && !request.payload && epocharchive.fence == fs.Unavailable then {
          if let held = custody.link then {
            var keeper = held
            let recovered = journal.recovery.recover keeper (ref custody.subject)
            custody.link = Some keeper
            if recovered == fs.Damaged then print "fs: damaged evidence for the signed close\n"
          }
        }
        if journal.decide custody request == fs.Ok && custody.subject.valid then {
          for i in 0..SESSIONS {
            let lease = ref leases[i]
            if lease.owner == owner && !lease.bound then {
              lease.bound = true
              lease.selection = custody.subject.stamp.selection
            }
          }
        }
      }
    }
    if let a = opening.port then admit table custody a mounted opening.source (clone notify) (clone retired)
  }
}

fn loadmount m ref Mount, admission std.fs.Status, creating bool -> std.fs.Status = {
  use membership.journal std.fs
  initialize m
  if admission != fs.Ok then return admission
  let pin = journal.restore ()
  if pin == fs.Ok then {
    filesystem = journal.current.fs
    publication.domains[0] = filesystem
  } else if pin != fs.Missing then return pin
  let reserved, claim = journal.founding ()
  if reserved == fs.Ok then {
    if !blobs.same claim.physical m.filesystem then return fs.Damaged
    if pin == fs.Ok then {
      if !blobs.same (journal.foundingid claim) journal.current.fs || !blobs.same claim.account.id journal.current.origin then return fs.Damaged
    } else if !creating then return fs.Denied
    journalbase = 1
  } else if reserved != fs.Missing then return reserved
  let mounted = archive.restore GENERATIONS
  if mounted != fs.Ok then return mounted
  if !projection.check () then return fs.Damaged
  journal.replay ()
}

fn restore m ref Mount, admission std.fs.Status -> std.fs.Status = loadmount m admission false

fn run m ref Mount, admission std.fs.Status = {
  let mounted = restore m admission
  sessions m mounted
}

fn mount m ref Mount -> std.fs.Status = {
  var admission = status (blobs.failure m.error)
  if let storage = m.archive then {
    let r = recordmount storage
    admission = if r == 0 then std.fs.Ok else status (blobs.failure r)
  }
  restore m admission
}

fn main = {
  let _, boot = endpoint Mount
  var m = try recv boot
  let mounted = mount (ref m)
  sessions m mounted
}
