-- Each root attachment introduces a private request/reply pair. A worker
-- owns its handles until that pair closes. Dispatch has no suspension point
-- between checking the base and installing the complete publication.
-- Two of the cell's fixed tables bound the sessions, and running out of
-- either ends the service. Each session takes one of 64 data stacks, beside
-- those of the calls, web_read and the transfer worker, which tests/fs-wait.py
-- adds up. Each also holds three of 96 channel records: its pair and one
-- question to the custodian or the worker. The rest is at most 48, since a
-- message's handles take records when it arrives, and one turn can bring
-- a message to every receiver: 14 of main's own, 7 of a transfer, 6 of an
-- attachment on each root, 8 installed inboxes with a fault in hand each, 4
-- faults that wait for a transfer, and the change that waits sleep on.
-- That is 78 with ten sessions. tests.fs_records brings most of it at once.
const SESSIONS int = 10

const HANDLES int = 16
const STAGE_BYTES int = 524288

-- A CLOSE that brings a whole body in one Memory takes at most this.
const MAP_MAX int = 536870848

-- Mount.error carries a negative failure or one of two successful results.
-- Zero is the original mount. Keep the installed boot interface unchanged.
const MOUNT_PROJECT int = 1

-- A project whose root is the catalogue of its branches, not Main's files.
const MOUNT_COLLECTION int = 2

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
-- the revision chain from the publication. A save on a branch keeps that
-- branch's File ID with the descriptor and blob of its entry's new body.
-- A small body stays here, since a store lookup takes milliseconds.
type Saved = rec
  info std.fs.FileInfo,
  request std.fs.RequestId,
  grant int,
  op int,
  stamp std.fs.Token,
  session int,
  closed std.fs.Token,
  sync bool,
  small bool,
  body arr compact.LIMIT byte,
  branch int,
  entry std.fs.BlobInfo,
  entryblob std.fs.Digest

global files arr HANDLES Handle
global stages arr HANDLES arr STAGE_BYTES byte

const GENERATIONS int = 1024

global history buffer GENERATIONS Saved
global filesystem arr 16 byte
global project bool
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

fn key generation int -> std.fs.Digest = {
  if branch.selected.magic != 0 && generation > branch.selected.base then return branch.key branch.selected.id (generation - branch.selected.base)
  physicalkey (journalbase + generation)
}

fn receipt grant int, id std.fs.RequestId -> int = receiptin 0 grant id

-- Two branches can each use one request ID under the same grant.
fn receiptin branch int, grant int, id std.fs.RequestId -> int = {
  for i in 0..history.len {
    if history[i].branch == branch && history[i].grant == grant && history[i].request.client == id.client && history[i].request.number == id.number then return i + 1
  }
  0
}

fn receiptat scope int, id std.fs.RequestId -> int = {
  let node = ref tree.nodes[scope]
  receiptin views.slots[node.view].branch node.id id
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
    files[i] = Handle { owner = owner, token = std.fs.Token { epoch, serial }, node = node, target = node, mode = mode, generation = generation, membership = epoch_archive.selected.head }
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

fn opened owner int, scope int, node int, generation int, mode int, expected std.fs.Token, prefix ref tree.Trace, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs
  if node < 0 && (mode == fs.READ || mode == fs.EDIT_INFO) then return fs.Reply { status = fs.Missing }
  if node >= 0 && mode == fs.WRITE + fs.EXCLUSIVE then return fs.Reply { status = fs.Occupied }
  var chain = copy prefix
  var target = node
  var targetstatus = fs.Ok
  if node >= 0 then {
    let followed, end = tree.follow scope node generation chain
    targetstatus = followed
    target = end
    if followed != fs.Ok && mode != fs.EDIT_INFO then return fs.Reply { status = followed }
  }
  let i = issue owner node mode generation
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
    reply.info = tree.infoat node generation
  }
  if !fs.same expected (fs.any ()) && (node < 0 || !fs.same expected reply.info.revision && (mode != fs.EDIT_INFO || target < 0 || !fs.same expected (tree.infoat target generation).revision)) then reply.status = fs.Conflict
  if reply.status == fs.Ok && mode != fs.EDIT_INFO && fs.hasblob reply.info then reply.status = verifybody i reply.info.blob gate tree.nodes[scope].id
  if epoch_archive.fence != fs.Ok then reply.status = if mode == fs.READ then epoch_archive.fence else fs.Conflict
  if reply.status != fs.Ok then f.owner = 0 else reply.file = f.token
  reply
}

-- A lazy iterator handle has the same verification and retirement rules as OPEN.
-- An open or a read checks the descriptor: the payload's digest was checked
-- when the blob was sealed, imported or fetched, and the store checks each
-- block where it is read.
fn verifybody i int, id std.fs.Digest, gate ref membership.journal.Gate, grant int -> std.fs.Status = {
  let f = ref files[i]
  f.hashstate = Hashing
  let checked = blobs.descriptor id id
  var result = status checked.status
  if checked.status == blobs.Unavailable && membership.journal.current.pinned then result = membership.journal.fetchbody gate grant f.token
  let retired = f.hashstate == Retired
  f.hashstate = Idle
  if retired then {
    let _ = release i
    return std.fs.Denied
  }
  f.verified = result == std.fs.Ok
  result
}

fn openfile owner int, scope int, parent int, generation int, q ref std.fs.Request, path str, trace ref tree.Trace, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs
  if q.mode != fs.READ && q.mode != fs.WRITE && q.mode != fs.WRITE + fs.EXCLUSIVE && q.mode != fs.EDIT_INFO then return fs.Reply { status = fs.Invalid }
  let access, anchor, node, start = tree.walkat scope parent path generation trace
  if access != fs.Ok then return fs.Reply { status = access }
  var r = opened owner scope node generation q.mode q.expected trace gate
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
    std.blit stages[i][offset..end] bytes
  } else {
    var code = 0
    if !f.spilled then {
      f.spilled = true
      if f.size != 0 then code = cache.edit i blobs.HEADER stages[i][0..f.size]
    }
    if code >= 0 then code = cache.edit i (blobs.HEADER + offset) bytes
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
  let cipher = if files[i].cipherdraft then recordadopt (private_blob.SEAL_SLOT + i) 0 else 0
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
    if epoch_archive.active () then blobs.finishchecked created now sync info.blob else blobs.finish created now sync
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
  if epoch_archive.fence != fs.Ok || !blobs.same f.membership epoch_archive.selected.head then return fs.Conflict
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
    if n.id != 1 then {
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
    let spare, _ = tree.spare tree.nodes[f.parent].view
    if count > spare || nextid < 2 || nextid > lastid || count - 1 > lastid - nextid then return fs.Full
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

-- The local group's SYNC waits for a store generation that includes
-- this blob. A pinned journal still needs the blob durable first.
fn publish i int, owner int, scope int, id std.fs.RequestId, flags int, body str, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs membership.journal
  let f = ref files[i]
  if f.writeerror != fs.Ok then return fs.Reply { status = f.writeerror }
  let view = tree.nodes[scope].view
  let sync = flags == fs.SYNC
  var info = fs.FileInfo { filesystem = filesystem }
  var first = 0
  let allowed = checkclose scope f info first
  if allowed != fs.Ok then return fs.Reply { status = allowed }
  if body.len != 0 then {
    let copied = writeat i 0 body
    if copied.status != fs.Ok then return copied
  }
  let bodywrite = f.fields & archive.BODY != 0
  if bodywrite && collection.active && view == 0 then {
    let named = revisionbody i (ref info) first
    if named != fs.Ok then return fs.Reply { status = named }
  }
  var now = 0
  if bodywrite then {
    if epoch_archive.active () && !journal.current.pinned then {
      if let t = epoch_archive.savetime tree.nodes[scope].id info.file then now = t else return fs.Reply { status = fs.Denied }
    } else now = walltime ()
  }
  let created = if fs.hasblob info then load int info.descriptor 16 else now
  var preparation = blobs.Preparation { }
  if f.spilled && (f.size > blobs.EXTENT || epoch_archive.active ()) then {
    f.hashstate = Hashing
    let checked, exists = blobs.prepare i f.size created now (ref f.hashstate)
    let retired = f.hashstate == Retired
    f.hashstate = Idle
    if retired then return fs.Reply { status = fs.Denied }
    if checked.status != blobs.Ok then return fs.Reply { status = status checked.status }
    preparation = blobs.Preparation { Some checked.pin, exists }
    if receiptat scope id != 0 then return fs.Reply { status = fs.Conflict }
    let fresh = checkclose scope f info first
    if fresh != fs.Ok then return fs.Reply { status = fresh }
  }
  let inlinebody = bodywrite && compact.eligible f (ref info) first
  if bodywrite then {
    if epoch_archive.active () || inlinebody then {
      if let p = preparation.pin then info.descriptor = p.descriptor else info.descriptor = fs.blobinfo f.size created now (sha256 stages[i][0..f.size])
      info.blob = sha256 info.descriptor
    } else {
      let sealed = sealstage i info (sync && journal.current.pinned) now preparation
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
  finishclose i info first owner scope id sync now preparation inlinebody
}

-- A catalogue body that starts as a revision becomes a branch's entry. Any
-- installed saves can be submitted; the entry keeps the maximal ones.
fn revisionbody i int, info ref std.fs.FileInfo, first int -> std.fs.Status = {
  use std.fs
  let f = ref files[i]
  if f.spilled || f.size < 8 || !revision.marked stages[i][0..f.size] then return fs.Ok
  if f.fields != archive.BODY || f.size % 24 != 8 || f.size > 8 + 24 * 2 * revision.TIPS then return fs.Invalid
  var tokens = buffer fs.Token
  for j in 0..f.size / 24 { push tokens (try decode fs.Token stages[i][8 + 24 * j..32 + 24 * j]) }
  let status, tips = revision.reduce tokens
  if status != fs.Ok then return status
  let bytes = revision.encode tips
  std.blit stages[i][0..bytes.len] bytes
  f.size = bytes.len
  if compact.eligible f info first then fs.Ok else fs.Invalid
}

-- Sealing can yield. Build the publication command in the serialized part
-- so a suspended session never reserves a data stack for it.
fn finishclose i int, selected std.fs.FileInfo, first int, owner int, scope int, id std.fs.RequestId, sync bool, now int, preparation blobs.Preparation, inlinebody bool -> std.fs.Reply = {
  use std.fs
  let f = ref files[i]
  var info = selected
  info.revision = fs.Token { epoch, u64 (history.len + 1) }
  var saved = Saved { info = info, request = id, grant = tree.nodes[scope].id, session = owner, closed = f.token, sync = sync }
  var command = publication.closecmd tree.nodes[scope].view f.parent f.path first f.fields saved
  if inlinebody then {
    var body = buffer compact.LIMIT byte
    for b in stages[i][0..f.size] { push body b }
    command.inlinebody = Some body
  }
  let result = if epoch_archive.active () then {
    let allowed = epoch_archive.authorize command saved
    if allowed != fs.Ok then return fs.Reply { status = allowed }
    if f.fields & archive.BODY != 0 then {
      let sealed = sealstage i info sync now preparation
      if sealed != fs.Ok then return fs.Reply { status = sealed }
    }
    epoch_archive.install saved true
  } else publication.local command saved true sync
  if result != fs.Ok && collection.active && f.fields & archive.BODY != 0 && !inlinebody then {
    copies.rows[copies.rows.len - 1].fresh = true
    retention.forget ()
  }
  if result != fs.Ok then return fs.Reply { status = result }
  fs.Reply { info = saved.info }
}

-- A whole body is the client's to map: a capability to the record's own
-- Space. Inline bodies first need an independent grantable record.
fn mapbody info std.fs.FileInfo, key std.fs.Digest -> std.fs.Reply = {
  use std.fs
  let n = load int info.descriptor 8
  if n < 0 || n > blobs.CAPACITY - blobs.HEADER then return fs.Reply { status = fs.Damaged }
  if n == 0 then return fs.Reply { info = info }
  if blobs.same key info.blob then {
    let loaded = compact.materialize info.blob
    if loaded != blobs.Ok then return fs.Reply { status = status loaded }
  }
  let size, space = recordgrant key
  if let body = space then {
    if size != n + blobs.HEADER && size != -(n + blobs.HEADER) then return fs.Reply { status = fs.Damaged }
    return fs.Reply { info = info, count = size, space = Some body }
  }
  fs.Reply { status = status (blobs.failure size) }
}

-- Every read fills this scratch before the same worker copies it into
-- its own Memory. There is no suspension point between those operations.
global mapchunk arr blobs.CHUNK byte

fn mapbytes info std.fs.FileInfo, offset int, count int, cached bool -> std.fs.Reply = {
  use std.fs
  let n = load int info.descriptor 8
  if n < 0 || n > blobs.CAPACITY - blobs.HEADER then return fs.Reply { status = fs.Damaged }
  if count <= 0 || count > fs.WINDOW || offset < 0 then return fs.Reply { status = fs.Invalid }
  if offset >= n then return fs.Reply { info = info }
  let size = if count > n - offset then n - offset else count
  if let mem = memcreate ((size + 4095) / 4096 * 4096) then {
    var pin = blobs.Pin { info.blob, info.descriptor, cached }
    var p = 0
    while p < size {
      let end = if size - p > blobs.CHUNK then p + blobs.CHUNK else size
      let read = blobs.read pin (offset + p) mapchunk[0..end - p]
      if read != blobs.Ok then return fs.Reply { status = status read }
      if !memwrite mem p mapchunk[0..end - p] then return fs.Reply { status = fs.Full }
      p = end
    }
    return fs.Reply { info = info, count = size, memory = Some (clone mem) }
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
    std.blit reply.data[0..reply.count] entry.name
  }
  iterator.cursor = if iterator.mode == fs.REFS then iterator.cursor + 1 else entry.sibling
  reply
}

-- Snapshot handles never leave their session. The original traversal
-- already checked every alias and the resolved target at this generation.
fn parentnode owner int, scope int, generation int, token std.fs.Token, trace ref tree.Trace -> std.fs.Status, int = {
  use std.fs
  var node = scope
  if !fs.same token (fs.any ()) then {
    let i = slot owner token
    if i < 0 then return fs.Stale, -1
    if files[i].mode != fs.READ then return fs.Invalid, -1
    let f = ref files[i]
    if generation != history.len then {
      assert f.generation == generation
      trace = f.chain
      return f.targetstatus, f.target
    }
    let allowed = current scope f true
    if allowed != fs.Ok then return allowed, -1
    trace = f.prefix
    node = f.node
  }
  let allowed = tree.accessat scope node generation
  if allowed != fs.Ok then return allowed, -1
  return tree.follow scope node generation trace
}

fn mutate owner int, scope int, q ref std.fs.Request, path str, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs membership.journal
  if q.request.client == 0 || q.request.number == 0 then return fs.Reply { status = fs.Invalid }
  if q.mode != 0 && (q.op != fs.MOVE || q.mode != fs.EXCLUSIVE) then return fs.Reply { status = fs.Invalid }
  if q.op == fs.MOVE && !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.CrossFilesystem }
  let grant = tree.nodes[scope].id
  let previous = receiptat scope q.request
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
    let access, base = parentnode owner scope history.len q.destination trace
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
  if q.op == fs.DELETE && !fs.same q.expected (fs.any ()) then {
    if !fs.same q.expected (tree.infoat node history.len).revision then return fs.Reply { status = fs.Conflict }
    if tree.visible tree.nodes[node].child history.len != 0 then return fs.Reply { status = fs.Occupied }
  }
  if history.len == GENERATIONS then return fs.Reply { status = fs.Full }
  let name = path[start..path.len]
  if journal.current.pinned then {
    let result = journal.rebind gate grant q parent name occupied
    if result != fs.Ok then return fs.Reply { status = result }
    let kept = receipt grant q.request
    if kept == 0 then return fs.Reply { status = fs.Damaged }
    return fs.Reply { info = history[kept - 1].info }
  }
  localbinding grant q node parent name occupied
}

-- Keep the publication command off the suspended session's data stacks.
fn localbinding grant int, q ref std.fs.Request, node int, parent int, name str, occupied int -> std.fs.Reply = {
  use std.fs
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
  if op == fs.RECOVER || op == fs.GET || op == fs.INFO || op == fs.MAP || op == fs.LIST || op == fs.NEXT || op == fs.PATH_PREFIX || op == fs.HEAD || op == fs.REFS || op == fs.COPY_EXPORT || op == fs.WAIT || op == fs.REVISION then return false
  true
}

fn handle owner int, view int, root int, resolved ref int, generation int, q ref std.fs.Request, prefix str, gate ref membership.journal.Gate -> std.fs.Reply = {
  use std.fs
  if epoch_archive.fence != fs.Ok then {
    if q.op == fs.LOOKUP then return fs.Reply { status = (if q.mode == fs.WRITE then fs.Conflict else if q.offset <= 0 || q.mode != 0 then fs.Invalid else epoch_archive.fence) }
    if q.op == fs.OPEN then return fs.Reply { status = (if q.mode == fs.WRITE || q.mode == fs.EDIT_INFO || q.mode == fs.WRITE + fs.EXCLUSIVE then fs.Conflict else epoch_archive.fence) }
    if q.op == fs.PUT || q.op == fs.SETINFO || q.op == fs.MOVE || q.op == fs.DELETE || q.op == fs.COPY || q.op == fs.COPY_PREPARE || q.op == fs.COPY_IMPORT then return fs.Reply { status = fs.Conflict }
    if q.op == fs.LIST || q.op == fs.REFS || q.op == fs.COPY_EXPORT then return fs.Reply { status = epoch_archive.fence }
  }
  if copy resolved < 0 then {
    let access = resolvescope view root resolved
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
  if q.op == fs.COPY_EXPORT then return copy_transfer.snapshot owner scope q gate
  if q.op == fs.COPY_IMPORT then return copy_transfer.receive owner scope q gate
  if q.op == fs.MOVE || q.op == fs.DELETE then return mutate owner scope q path gate
  if q.op == fs.OPEN || q.op == fs.LIST then {
    var trace = tree.emptytrace ()
    let access, parent = parentnode owner scope generation q.file trace
    if access != fs.Ok then return fs.Reply { status = access }
    if q.op == fs.OPEN then return openfile owner scope parent generation q path trace gate
    let i = issue owner parent fs.LIST generation
    if i < 0 then return fs.Reply { status = fs.Full }
    files[i].chain = trace
    files[i].cursor = tree.nodes[parent].child
    return fs.Reply { file = files[i].token }
  }
  if q.op == fs.REFS then {
    if q.mode != 0 || q.count != 32 then return fs.Reply { status = fs.Invalid }
    let access = tree.live scope
    if access != fs.Ok then return fs.Reply { status = access }
    let i = issue owner scope fs.REFS history.len
    if i < 0 then return fs.Reply { status = fs.Full }
    let blob = try decode fs.Digest q.data[0..32]
    backlinks.collect i scope blob
    return fs.Reply { file = files[i].token }
  }
  if q.op == fs.LOOKUP then {
    if q.offset <= 0 || q.mode != 0 && q.mode != fs.WRITE then return fs.Reply { status = fs.Invalid }
    if q.mode == fs.WRITE then {
      if q.offset == 1 || fs.same q.expected (fs.any ()) then return fs.Reply { status = fs.Invalid }
      if !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.CrossFilesystem }
    }
    let node = tree.byidin tree.nodes[scope].view q.offset
    if tree.accessat scope node generation != fs.Ok then return fs.Reply { status = fs.Missing }
    var trace = tree.emptytrace ()
    if q.mode == 0 then return opened owner scope node generation fs.READ (fs.any ()) trace gate
    if let _ = (tree.infoat node history.len).alias then return fs.Reply { status = fs.Conflict }
    let r = opened owner scope node generation fs.WRITE q.expected trace gate
    if r.status == fs.Ok then files[slot owner r.file].fields = archive.BODY
    return r
  }
  let grant = tree.nodes[scope].id
  let closing = q.op == fs.CLOSE
  if closing && q.mode != 0 && q.mode != fs.SYNC && q.mode != fs.DISCARD then return fs.Reply { status = fs.Invalid }
  if q.op == fs.RECOVER then {
    if tree.live scope != fs.Ok then return fs.Reply { status = fs.Denied }
    let saved = receiptat scope q.request
    if saved == 0 then return fs.Reply { status = fs.Missing }
    return fs.Reply { info = history[saved - 1].info }
  }
  let i = slot owner q.file
  if i < 0 then {
    if closing && q.mode != fs.DISCARD then {
      let saved = receiptat scope q.request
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
  if closing then {
    if f.mode == fs.READ && q.mode != 0 then return fs.Reply { status = fs.Invalid }
    if f.mode == fs.READ || q.mode == fs.DISCARD then { return fs.Reply { status = release i } }
    if q.request.client == 0 || q.request.number == 0 then return fs.Reply { status = fs.Invalid }
    if receiptat scope q.request != 0 then {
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
      let checked = verifybody i info.blob gate grant
      if checked != fs.Ok then return fs.Reply { status = checked }
    }
    if q.op == fs.MAP && q.offset == 0 && q.count == 0 then return mapbody info info.blob
    if q.op == fs.MAP then return mapbytes info q.offset q.count false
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
  var pin = blobs.Pin { info.blob, info.descriptor, false }
  r.status = status (blobs.read pin q.offset r.data[0..r.count])
  if r.status != fs.Ok then r.count = 0
  r
}

-- Every sleeping session holds a reader of the current Channel. Closing it
-- wakes them all, and a session that is slow to look leaves nothing behind.
type Turn = rec open opt wchan bool, ended opt rchan bool

global turn Turn
global changes int

-- Call after a change to the visible namespace or a new receipt, which a peer
-- needs too, and to end the wait of a canceled session, whose select would
-- sleep on.
fn changed = {
  changes = changes + 1
  turn = Turn { }
}

fn nextchange now ref Turn -> rchan bool = {
  if let current = now.ended then {
    let mine = clone current
    now.ended = Some current
    return mine
  }
  let open, ended = channel bool
  let mine = clone ended
  now.open = Some open
  now.ended = Some ended
  mine
}

-- What a session keeps of its request while it waits.
-- The listing is a handle of its own when it waits for the entries of a folder.
type Wait = rec
  filesystem arr 16 byte,
  file int,
  seen std.fs.Token,
  listing std.fs.Token

-- The status that ends a wait, or None while a lookup of the same identity
-- would still show the revision seen. Like a lookup it follows an alias.
-- With no revision seen, a missing file is one that has yet to arrive.
-- A listing is looked up only after the access check, which can yield while a
-- sweep releases the handles. Its wait also ends when an alias that led to the
-- folder, or the folder itself, has another target.
fn waited owner int, view int, scope int, resolved ref int, w Wait, gate ref membership.journal.Gate -> opt std.fs.Status = {
  use std.fs
  let entries = !fs.same w.listing (fs.any ())
  if w.file < 0 || entries == (w.file > 0) then return Some fs.Invalid
  if !entries && !blobs.same w.filesystem filesystem then return Some fs.CrossFilesystem
  if gate.owner != 0 && !authorized owner then return Some fs.Denied
  let access = membership.journal.check gate scope false false
  if access != fs.Ok then return Some access
  if epoch_archive.fence != fs.Ok then return Some epoch_archive.fence
  if copy resolved < 0 then {
    let found = resolvescope view scope resolved
    if found != fs.Ok then return Some found
  }
  let branch = views.slots[view].branch
  if branch != 0 && !views.standing branch then return Some fs.Missing
  if entries then {
    let i = slot owner w.listing
    if i < 0 || files[i].mode != fs.LIST then return Some fs.Invalid
    let f = ref files[i]
    if tree.access (copy resolved) f.node != fs.Ok then return Some fs.Missing
    if tree.checktrace (copy resolved) f.chain f.generation != fs.Ok || tree.nodes[f.node].aliasversion > f.generation then return Some fs.Ok
    return if tree.listsame f.node f.generation history.len then None else Some fs.Ok
  }
  let node = tree.byidin view w.file
  if tree.access (copy resolved) node != fs.Ok then return if fs.same w.seen (fs.any ()) then None else Some fs.Missing
  var trace = tree.emptytrace ()
  let followed, target = tree.follow (copy resolved) node history.len trace
  if followed != fs.Ok then return Some followed
  if fs.same (tree.infoat target history.len).revision w.seen then None else Some fs.Ok
}

fn resolvescope view int, id int, scope ref int -> std.fs.Status = {
  if epoch_archive.fence != std.fs.Ok && id != 1 then return epoch_archive.fence
  let node = tree.byidin view id
  let status = if node < 0 then std.fs.Missing else tree.live node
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

-- The source cell's ordinary session carries only public share operations
-- and attaches with scope 0 and no payload. Init's blob lookups go to admit.
-- A wait counts the changes before it compares and sleeps only if there was
-- none since, as the access check can yield. Its select is here because a
-- function that suspends has data stacks above its caller's, and a sleeping
-- session must hold no more than an idle one.
-- Capture the complete publication prefix before acknowledging the grant.
-- Only this worker knows the generation. The client cannot request an older one.
fn serve slot int, owner int, a std.fs.Attach, mounted std.fs.Status, dest shared.Client, custody membership.journal.Gate, source bool, done wchan int -> int = {
  use std.fs membership.journal
  var provider = dest
  var keeper = custody
  if let work = provider.out then {
    keeper.transfer.out = Some (clone work)
    provider.out = Some work
  }
  var port = a
  if branch.mode == branch.BASE && !source && port.access == fs.Ordinary then port.access = fs.ReadOnly
  let payload = port.access == fs.Payload
  var ready = if source && (port.scope != 0 || port.access != fs.Ordinary) then fs.Invalid else mounted
  var info = fs.FileInfo { }
  var scope = -1
  var view = -1
  var cached = false
  if ready == fs.Ok && !source then ready = journal.check keeper port.scope payload false
  if ready == fs.Ok && !payload && !source then {
    let opened, shown = views.open port.blob port.access
    ready = opened
    view = shown
    if ready == fs.Ok then ready = resolvescope view port.scope scope
  }
  var snapshot = false
  var first = true
  let generation = history.len
  if ready == fs.Ok && payload then {
    var found = blobs.descriptor port.blob port.blob
    if found.status == blobs.Unavailable then {
      found = blobs.descriptor (blobs.cachekey port.blob) port.blob
      cached = found.status == blobs.Ok
      if cached then cache.touch port.blob
    }
    if found.status == blobs.Ok then leases[slot].payload = Some port.blob
    ready = status found.status
    info = fs.FileInfo { blob = port.blob, descriptor = found.pin.descriptor }
  }
  var prefix = buffer fs.PART byte
  let admission = ready
  if !port.acknowledge || send port.tx fs.Reply { status = admission } && admission == fs.Ok then loop {
    var asked = Wait { }
    var waits = false
    for var request in port.rx {
      let initial = first
      first = false
      var reply = fs.Reply { status = ready }
      if prefix.len != 0 then {
        if request.op != fs.OPEN && request.op != fs.MOVE && request.op != fs.COPY && request.op != fs.COPY_PREPARE then break
      } else if request.op == fs.PATH_PREFIX then {
        if request.path.len != fs.PART then break
        for b in request.path { push prefix b }
        continue
      }
      if branch.mode == branch.BASE && request.op == fs.WAIT && ready == fs.Ok then reply.status = fs.Denied else if source then {
        let progress = if request.op == fs.SHARE_EXPORT_RANGE && request.mode == 1 then Some (clone port.tx) else None
        if ready != fs.Ok then reply.status = ready else if request.op == fs.SHARE_HOLDS then reply.status = cache.holds request else reply = shared.call provider request progress
      } else if payload && request.op != fs.MAP then reply.status = fs.Denied else if ready == fs.Ok then {
        let pin = request.op == fs.SNAPSHOT
        let writing = !pin && writable owner request
        let live = request.op == fs.WAIT || request.op == fs.RECOVER || snapshot && (request.op == fs.REFS || request.op == fs.REVISION)
        let fixed = snapshot || view > 0 && views.slots[view].branch == 0
        let access = if writing && port.access != fs.Ordinary || fixed && live then fs.Denied else journal.check keeper port.scope payload writing
        if access != fs.Ok then reply.status = access else if keeper.owner == 0 || authorized owner then {
          if pin then {
            if initial && port.access == fs.ReadOnly then snapshot = true else reply.status = fs.Denied
          } else if payload && request.offset == 0 && request.count == 0 then reply = mapbody info (if cached then blobs.cachekey info.blob else info.blob) else if payload then reply = mapbytes info request.offset request.count cached else if request.op == fs.WAIT then {
            asked = Wait { request.filesystem, request.offset, request.expected, request.file }
            waits = true
            break
          } else reply = if request.op == fs.REVISION then if request.mode == fs.LATE then latereply view scope request else revisionreply view port.scope request else handle owner view port.scope scope (if snapshot then generation else history.len) request prefix keeper
        }
        if keeper.owner != 0 && !authorized owner then {
          keeper.retired = true
          reply = fs.Reply { status = fs.Denied }
        }
      }
      if keeper.retired && ready == fs.Ok then {
        releasehandles owner
        ready = fs.Denied
      }
      trim prefix
      if !send port.tx reply || keeper.retired then break
    }
    if !waits then break
    var here = true
    loop {
      let before = changes
      if let status = waited owner view port.scope scope asked keeper then {
        here = send port.tx fs.Reply { status = status }
        break
      }
      if changes != before then continue
      let next = nextchange (ref turn)
      select {
        recv next _ => { }
        recv port.rx _ => here = false
      }
      if !here then break
    }
    if !here || keeper.retired || keeper.owner != 0 && !authorized owner then break
  }
  leases[slot].payload = None
  releasehandles owner
  if view >= 0 then views.close view
  try send done slot
  0
}

fn initialize m ref Mount = {
  project = m.error == MOUNT_PROJECT || m.error == MOUNT_COLLECTION
  filesystem = m.filesystem
  nextid = m.first
  lastid = if m.last == std.fs.MAIN then m.last - 1 else m.last
  collection.whole = m.error == MOUNT_COLLECTION
  epoch = m.epoch
  copy_transfer.domain = m.copydomain
  push tree.nodes tree.Node { id = 1 }
  push tree.bindings tree.Binding { }
  push publication.domains filesystem
  push publication.rows resolver.Row { file = publication.file 1 }
}

-- The revision a branch or an exact view shows now, for a fork, a review
-- or a link to name. On the catalogue a request without bytes asks for the
-- branch whose File ID it gives, and one with two revisions for the saves
-- that they share.
fn revisionreply view int, scope int, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if q.mode != 0 then return fs.Reply { status = fs.Invalid }
  var tokens = buffer fs.Token
  if view == 0 && !collection.active || q.offset < 0 then return fs.Reply { status = fs.Invalid }
  if view == 0 && q.count != 0 then {
    if q.count < q.offset || q.count > q.data.len then return fs.Reply { status = fs.Invalid }
    if scope != 1 then return fs.Reply { status = fs.Denied }
    let known = revision.common q.data[0..q.offset] q.data[q.offset..q.count] tokens
    if known != fs.Ok then return fs.Reply { status = known }
  } else {
    var ready = views.installed view
    if view == 0 then {
      if tree.access (tree.byid scope) (tree.byid q.offset) != fs.Ok then return fs.Reply { status = fs.Missing }
      ready = views.pending publication.groups.len
      if !revision.markentry projection.currentheads q.offset ready then return fs.Reply { status = fs.Invalid }
    } else if q.offset != 0 || q.count != 0 then return fs.Reply { status = fs.Invalid }
    for t in compact.parents (collection.contextof ready) { push tokens t }
  }
  let status, tips = revision.reduce tokens
  if status != fs.Ok then return fs.Reply { status = status }
  let bytes = revision.encode tips
  var r = fs.Reply { count = bytes.len }
  std.blit r.data[0..bytes.len] bytes
  r
}

-- A closed branch has no place in the tree, so only a session on the whole
-- catalogue can ask.
fn latereply view int, scope int, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if view != 0 || !collection.active || q.offset < 0 || q.count != 0 then return fs.Reply { status = fs.Invalid }
  if tree.nodes[scope].id != 1 then return fs.Reply { status = fs.Denied }
  let id, tips = revision.late q.offset
  if id == 0 then return fs.Reply { status = fs.Missing }
  let bytes = revision.encode tips
  var r = fs.Reply { info = fs.FileInfo { filesystem = filesystem, file = id }, count = bytes.len }
  std.blit r.data[0..bytes.len] bytes
  r
}

type Lease = rec
  owner int,
  bound bool,
  retired bool,
  selection std.fs.Digest,
  payload opt std.fs.Digest

global leases arr SESSIONS Lease

fn leaseindex owner int -> int = {
  if owner != 0 then for i in 0..SESSIONS { if leases[i].owner == owner then return i }
  -1
}

fn authorized owner int -> bool = {
  let i = leaseindex owner
  i >= 0 && !leases[i].retired
}

type Sessions = rec
  installed arr 8 opt task int,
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
    if !lease.bound || lease.retired || live && blobs.same lease.selection custody.subject.stamp.selection then continue
    leases[i].retired = true
    releasehandles lease.owner
    table.workers[i] = None
    changed ()
  }
}

fn installedinbox table ref Sessions, a ref std.fs.Attach, mounted std.fs.Status = {
  if let pages = a.pages then {
    var index = -1
    for i in 0..table.installed.len {
      if table.installed[i] then continue
      index = i
      break
    }
    if index >= 0 then {
      var dest = shared.Client { }
      if let port = table.provider.out then {
        dest.out = Some (clone port)
        table.provider.out = Some port
      }
      table.installed[index] = Some (spawn coro shared.installed a.blob (-a.scope) pages dest mounted)
    }
  }
}

fn admit table ref Sessions, custody ref membership.journal.Custody, given std.fs.Attach, mounted std.fs.Status, source bool, notify wchan int, retired rchan int = {
  use std.fs
  var a = given
  if source && a.access == fs.Payload && !a.acknowledge && a.scope < 0 && a.scope >= -ranges.MAX_CHUNKS * ranges.CHUNK then {
    installedinbox table (ref a) mounted
    return
  }
  let lookup = if a.pages then false else source && a.access == fs.Payload && a.scope == 0 && a.acknowledge
  if lookup then {
    shared.resolve a.blob (clone a.tx) (ref table.provider) mounted
    return
  }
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
      recv retired i => finish table (try i)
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
    leases[slot] = Lease { owner = table.count }
    var opening = a
    if let pages = opening.pages then {
      let ready = if source && opening.access == fs.Payload && opening.scope == 0 then mounted else fs.Denied
      table.workers[slot] = Some (spawn coro shared.pages slot opening.blob (clone opening.tx) pages dest ready notify)
    } else {
      var keeper = membership.journal.Gate { owner = table.count }
      if let gate = table.gate.out then {
        keeper.out = Some (clone gate)
        table.gate.out = Some gate
      }
      table.workers[slot] = Some (spawn coro serve slot table.count opening mounted dest keeper source notify)
    }
  } else if a.acknowledge then {
    select {
      send a.tx fs.Reply { status = fs.Full } _ => { }
      default => { }
    }
  }
}

type Opening = rec port opt std.fs.Attach, source bool

fn sessions m ref Mount, mounted std.fs.Status = {
  use membership.journal std.fs
  if mounted != fs.Ok then print "fs: archive unavailable\n"
  var table = Sessions { }
  var custody = journal.Custody { }
  if let notices = m.notices then if let first = recv notices then {
    var grant = first
    if let tx = grant.out then if let rx = grant.inbox then {
      custody.link = Some (std.vault.link tx rx)
      m.notices = Some notices
    }
  }
  let ask, checks = channel journal.Check
  table.gate.out = Some ask
  let notify, retired = channel int SESSIONS
  var transfers = journal.current.pinned
  if m.source then transfers = true
  if transfers then {
    let port, work = channel shared.Operation 1
    table.provider.out = Some port
    if let tx = m.websend then if let rx = m.webrecv then {
      let opens, requests = channel transfer.Open 1
      table.webworker = Some (spawn coro web_read.serve requests tx rx)
      m.provider = Some opens
    }
    table.transferworker = Some (spawn coro shared.worker work shared.Provider { m.provider })
  }
  loop {
    var opening = Opening { }
    select {
      recv m.notices change => {
        if change then { } else m.notices = None
        sweep table custody
      }
      recv retired message => {
        let i = try message
        let _ = finish table i
      }
      recv m.root message => {
        let a = try message
        opening.port = Some a
      }
      recv m.source message => {
        if message then { } else {
          m.source = None
          continue
        }
        let a = try message
        opening.source = true
        opening.port = Some a
      }
      recv checks message => {
        let request = try message
        let owner = request.owner
        if mounted == fs.Ok && !request.payload && epoch_archive.fence == fs.Unavailable then {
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

-- The common base ends at the verified prefix, even if both sides grew.
fn loadmount m ref Mount, admission std.fs.Status, creating bool -> std.fs.Status = {
  use membership.journal std.fs
  initialize m
  if admission != fs.Ok then return admission
  if m.error > MOUNT_COLLECTION || project && creating then return fs.Denied
  let pin = journal.restore ()
  if pin == fs.Ok then {
    if project then return fs.Denied
    filesystem = journal.current.fs
    publication.domains[0] = filesystem
  } else if pin != fs.Missing then return pin
  let reserved, claim = journal.founding ()
  if reserved == fs.Ok then {
    if project then return fs.Denied
    if !blobs.same claim.physical m.filesystem then return fs.Damaged
    if pin == fs.Ok then {
      if !blobs.same (journal.foundingid claim) journal.current.fs || !blobs.same claim.account.id journal.current.origin then return fs.Damaged
    } else if !creating then return fs.Denied
    journalbase = 1
  } else if reserved != fs.Missing then return reserved
  if branch.requested () then {
    let prepared = branch.prepare m
    if prepared != fs.Ok then return prepared
  }
  let limit = if branch.mode == branch.BASE then branch.selected.base else GENERATIONS
  if project then collection.begin ()
  let mounted = archive.restore limit
  if mounted != fs.Ok then return mounted
  if !projection.check () then return fs.Damaged
  if project then { let _ = retention.reserve () }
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

fn main boot rchan Mount = {
  var m = try recv boot
  let mounted = mount (ref m)
  sessions m mounted
}
