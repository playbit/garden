-- Public exports use a descriptor with both times zero. A verified private
-- file, even one with those same times, does not confer an export receipt.
type Provider = rec out opt wchan transfer.Open

-- A private read binds the signed assignment to its open handle and admission head.
type Assignment = rec
  domain private_blob.Domain,
  id std.fs.Digest,
  expected std.fs.BlobInfo,
  owner int,
  file std.fs.Token,
  head std.fs.Digest

fn live a ref Assignment -> bool = {
  let i = slot a.owner a.file
  i >= 0 && files[i].hashstate == Hashing && authorized a.owner && !membership.journal.pending && !membership.journal.current.forked && epoch_archive.fence == std.fs.Ok && blobs.same a.head epoch_archive.selected.head
}

type Operation = rec
  op int,
  tag u64,
  offset int,
  count int,
  digest std.fs.Digest,
  memory opt cap Memory,
  reply opt wchan std.fs.Reply,
  assigned opt Assignment,
  cachedonly bool,
  progress opt wchan std.fs.Reply

type Client = rec out opt wchan Operation

-- A put that cannot start is told so now, not once the worker is free:
-- a seal keeps the worker for as long as its hash takes.
fn call client ref Client, q ref std.fs.Request, progress opt wchan std.fs.Reply -> std.fs.Reply = {
  use std.fs
  if q.op == fs.SHARE_RANGE && (q.offset < 0 || q.count < 0 || q.count > fs.WINDOW) then return fs.Reply { status = fs.Invalid }
  if (q.op == fs.SHARE_INSTALL_RANGE || q.op == fs.SHARE_EXPORT_RANGE) && (q.mode < 0 || q.mode > 1) then return fs.Reply { status = fs.Invalid }
  let digest = try decode fs.Digest q.data[0..32]
  if q.op == fs.SHARE_MAP || q.op == fs.SHARE_GRANT || q.op == fs.SHARE_RANGE then {
    var local = read digest q.op q.offset q.count
    if q.op != fs.SHARE_RANGE || local.status != fs.Missing then return local
  }
  if (q.op < fs.SHARE_EXPORT || q.op > fs.SHARE_WRITE) && q.op != fs.SHARE_RANGE && q.op != fs.SHARE_EXPORT_RANGE && q.op != fs.SHARE_INSTALL_RANGE then return fs.Reply { status = fs.Denied }
  if q.op == fs.SHARE_WRITE && q.offset == 0 && transfer.taken () then return fs.Reply { status = fs.Busy }
  submit client Operation { q.op, q.request.number, q.offset, q.count, digest, q.memory, None, None, q.mode == 1, progress }
}

fn submit client ref Client, request Operation -> std.fs.Reply = {
  if let port = client.out then {
    client.out = Some (clone port)
    let reply, result = channel std.fs.Reply 1
    var op = request
    op.reply = Some reply
    if send port op then if let r = recv result then return r
  }
  std.fs.Reply { status = std.fs.Unavailable }
}

fn recover client ref Client, assigned Assignment -> std.fs.Status = {
  let result = submit client { assigned = Some assigned }
  result.status
}

-- One transfer worker owns the blob stream and its data stacks.
-- Each operation supplies a fresh buffered reply. A closed caller
-- releases the result and the worker continues with its next request.
fn worker requests rchan Operation, dest Provider -> int = {
  var provider = dest
  for message in requests {
    var op = message
    if op.op == PAGE then {
      var verified = ranges.read op.digest op.offset op.count provider true
      finishpage op.digest op.offset verified
      continue
    }
    var result = std.fs.Reply { status = std.fs.Denied }
    if let assigned = op.assigned then {
      var a = assigned
      if live a then {
        let opened = private_blob.openchecked (ref a.domain) a.id a.expected provider { live a }
        if live a then result.status = status opened.status
      }
    } else result = request op provider
    if let reply = op.reply then select {
      send reply result _ => { }
      default => { }
    }
  }
  0
}

fn hex digest std.fs.Digest -> buffer 64 byte = {
  var digits = buffer 64 byte
  for b in digest {
    push digits "0123456789abcdef"[int b / 16]
    push digits "0123456789abcdef"[int b % 16]
  }
  digits
}

fn put pin ref blobs.Pin, provider ref Provider, account arr 16 byte -> blobs.Status = {
  var epoch = 0
  putobject pin provider account epoch { pos dst => blobs.read pin pos dst }
}

-- A buffered object gets its own RETAINED response. Only the complete
-- range export can answer the caller with the v2 ID.
fn putobject pin ref blobs.Pin, provider ref Provider, account arr 16 byte, epoch ref int, read (fn int, view byte -> blobs.Status) -> blobs.Status = {
  if let port = provider.out then {
    provider.out = Some (clone port)
    let output, replies = channel transfer.Offer 1
    let done, wait = channel bool 1
    let expected = copy epoch
    if send port transfer.Open { upload = true, account = account, epoch = expected, reply = output, done = wait } then if let received = recv replies then {
      var answer = received
      if let tx = answer.tx then if let rx = answer.rx then {
        if answer.epoch <= 0 || expected != 0 && answer.epoch != expected then return blobs.Integrity
        epoch = answer.epoch
        var stream = std.quic.Stream { tx, rx }
        let result = transfer.upload stream pin { pos dst => read pos dst }
        let _ = send done true
        return result
      }
    }
  }
  blobs.Unavailable
}

-- The blob id fetched from the provider, or, with put at least zero, the
-- put under way sealed: the blob its put bytes make.
fn obtain provider ref Provider, id std.fs.Digest, put int -> blobs.Result = {
  var base = buffer 1024 byte
  var selected = Provider { }
  if put < 0 then {
    let ready = cache.restore ()
    if ready != blobs.Ok then return blobs.Result { status = ready }
    let i = cache.find id
    if i >= 0 then base = cache.origins[i].base
    if let port = provider.out then {
      provider.out = Some (clone port)
      selected.out = Some port
    }
  }
  transfer.fetchpublic selected.out id base put
}

-- The key of the record that marks the blob id as a public one this
-- instance keeps: its receipt, written once the body was checked.
fn receiptof id std.fs.Digest -> std.fs.Digest = {
  var key = arr 40 byte
  store key 0 (load u64 "GRDNSHR1" 0)
  store key 8 id
  sha256 key
}

-- Older stores used a public mark and a canonical body. Preserve store
-- failures from either lookup so the caller can retry a capacity refusal.
fn legacy id std.fs.Digest -> blobs.Result = {
  var value = arr 8 byte
  let n = recordread (receiptof id) 0 value
  if n < 0 then return blobs.Result { status = blobs.failure n }
  if n != 8 || !blobs.same value "GRDNSHR1" then return blobs.Result { status = blobs.Integrity }
  blobs.descriptor id id
}

-- The descriptor of a blob the store has, which must be a public blob's:
-- both its times zero. No byte of the body is read.
fn described id std.fs.Digest -> std.fs.Status, std.fs.FileInfo, bool = {
  use std.fs
  var checked = blobs.descriptor (blobs.cachekey id) id
  let cached = checked.status == blobs.Ok
  if checked.status == blobs.Unavailable then {
    checked = legacy id
    if checked.status == blobs.Unavailable then return fs.Missing, fs.FileInfo { }, false
  }
  if checked.status != blobs.Ok then return status checked.status, fs.FileInfo { }, false
  let descriptor = checked.pin.descriptor
  if load int descriptor 16 != 0 || load int descriptor 24 != 0 then return fs.Damaged, fs.FileInfo { }, false
  fs.Ok, fs.FileInfo { blob = id, descriptor = descriptor }, cached
}

-- SHARE_MAP and SHARE_GRANT read a public blob this instance has by ID
-- and wait for no transfer: the cache record exists only after the body
-- was checked and sealed, and the store checks each block a cell
-- reads. SHARE_MAP answers the blob's descriptor and a copy of the q.count
-- bytes at q.offset, at most a WINDOW, or the descriptor alone for a count
-- of zero. SHARE_GRANT answers with the Space the blob's record is in, as
-- a whole-body MAP does (mapbody), for the caller to hand to the cell that
-- maps it.
fn read id std.fs.Digest, op int, offset int, count int -> std.fs.Reply = {
  use std.fs
  let found, info, cached = described id
  if found != fs.Ok then return fs.Reply { status = found }
  if op == fs.SHARE_GRANT then {
    let reply = mapbody info (if cached then blobs.cachekey id else id)
    if cached && reply.status == fs.Ok then cache.touch id
    return reply
  }
  if count == 0 then {
    if cached then cache.touch id
    return fs.Reply { info = info }
  }
  let reply = mapbytes info offset count cached
  if cached && reply.status == fs.Ok then cache.touch id
  reply
}

-- The put under way ends with nothing kept, and the draft is free again.
fn abandon = {
  let _ = recordadopt transfer.FETCH_SLOT 0
  transfer.putting = transfer.Putting { }
  transfer.release ()
}

-- SHARE_WRITE: the q.count bytes of q.memory, at most a WINDOW, are the
-- bytes at q.offset of the put under way, and a piece at offset zero starts
-- a put, under the tag in q.tag, which every later piece and the seal
-- repeat. A put is written in order and there is one at a time: Busy while
-- another put or a fetch has the draft, Conflict for a piece out of place
-- or of a put that lost the draft.
-- A piece that cannot be written ends the put.
fn piece q ref Operation -> std.fs.Reply = {
  use std.fs
  if q.offset < 0 || q.count < 0 || q.count > fs.WINDOW then return fs.Reply { status = fs.Invalid }
  if q.offset == 0 then {
    if !transfer.acquire () then return fs.Reply { status = fs.Busy }
    let cleared = recordadopt transfer.FETCH_SLOT 0
    if cleared < 0 then {
      transfer.release ()
      return fs.Reply { status = status (blobs.failure cleared) }
    }
    transfer.putting = transfer.Putting { open = true, tag = q.tag }
  }
  if !transfer.putting.open || q.tag != transfer.putting.tag || q.offset != transfer.putting.pos then return fs.Reply { status = fs.Conflict }
  transfer.putting.last = monotime ()
  if q.count == 0 then return fs.Reply { }
  if q.offset > blobs.CAPACITY - blobs.HEADER - q.count then return fs.Reply { status = fs.Full }
  var code = -2
  if let mem = q.memory then {
    code = 0
    var p = 0
    while p < q.count && code == 0 {
      let end = if q.count - p > blobs.CHUNK then p + blobs.CHUNK else q.count
      if !memread mem p putwindow[p..end] then code = -2
      p = end
    }
  }
  if code == 0 then code = cache.edit transfer.FETCH_SLOT (blobs.HEADER + q.offset) putwindow[0..q.count]
  if code < 0 then {
    abandon ()
    return fs.Reply { status = (if code == -2 then fs.Invalid else status (blobs.failure code)) }
  }
  transfer.putting.pos = q.offset + q.count
  fs.Reply { count = q.count }
}

-- A transfer of a public blob. SHARE_WRITE and SHARE_PUT keep the bytes a
-- client has: pieces, and then a seal of the put under way, which must be
-- the one q.tag names and have q.count bytes. The draft is hashed in steps that yield, as a fetched one
-- is, and its record named by the Blob ID that makes, which the reply
-- carries. SHARE_FETCH gets the blob q.digest names from the provider when
-- this instance lacks it, and SHARE_EXPORT uploads one it has. The retained origin is recorded after a
-- complete verified GET. A RETAINED reply identifies the uploaded blob alone.
fn request q ref Operation, provider ref Provider -> std.fs.Reply = {
  use std.fs
  if q.op == fs.SHARE_WRITE then return piece q
  if q.op == fs.SHARE_RANGE then return ranges.read q.digest q.offset q.count provider false
  if q.op == fs.SHARE_INSTALL_RANGE then {
    if q.cachedonly then {
      var offline = Provider { }
      return ranges.install q.digest offline
    }
    return ranges.install q.digest provider
  }
  var id = q.digest
  var kept = fs.Missing
  var sealing = -1
  if q.op == fs.SHARE_PUT then {
    if !transfer.putting.open || q.tag != transfer.putting.tag || q.count != transfer.putting.pos then return fs.Reply { status = fs.Conflict }
    transfer.putting = transfer.Putting { }
    sealing = q.count
  } else {
    let local, _, _ = described id
    kept = local
    if kept != fs.Ok && !(kept == fs.Missing && q.op == fs.SHARE_FETCH) then return fs.Reply { status = kept }
    if kept == fs.Missing then print "fs: public blob cache miss " (hex id) "\n"
  }
  if kept == fs.Missing then {
    let got = obtain provider id sealing
    if got.status == blobs.Busy then return fs.Reply { status = fs.Busy }
    if got.status != blobs.Ok then return fs.Reply { status = status got.status }
    id = got.pin.id
  }
  let found, info, cached = described id
  if found != fs.Ok then return fs.Reply { status = found }
  if q.op == fs.SHARE_EXPORT || q.op == fs.SHARE_EXPORT_RANGE then {
    var pin = blobs.Pin { id, info.descriptor, cached }
    cache.upload = Some id
    if q.op == fs.SHARE_EXPORT_RANGE then {
      let result = ranges.publish pin provider { ordinal =>
        if let tx = q.progress then {
          q.progress = Some (clone tx)
          select {
            send tx fs.Reply { status = fs.Busy, info = fs.FileInfo { file = ordinal } } _ => { }
            default => { }
          }
        }
      }
      cache.upload = None
      if cached && result.status == fs.Ok then cache.touch id
      return result
    }
    let sent = put pin provider (arr 16 byte)
    cache.upload = None
    if sent != blobs.Ok then return fs.Reply { status = status sent }
  }
  if cached then cache.touch id
  if kept == fs.Missing then {
    print "fs: verified public blob " (load int info.descriptor 8) " bytes " (hex id) "\n"
  }
  fs.Reply { info = info }
}

-- Internal worker message. Only an admitted page session issues it.
const PAGE int = -1

-- A one-shot lookup on the public root consumes no lease. The worker
-- can answer a cold metadata lookup directly on the launcher's channel.
fn resolve id std.fs.Digest, tx wchan std.fs.Reply, client ref Client, ready std.fs.Status = {
  use std.fs
  var meta = fs.Reply { status = ready }
  if ready == fs.Ok then {
    meta = read id fs.SHARE_GRANT 0 0
    if meta.status == fs.Missing then meta = ranges.metadata id
    if meta.status == fs.Missing then {
      meta.status = fs.Unavailable
      if let work = client.out then {
        client.out = Some (clone work)
        let queued = select {
          send work Operation { op = fs.SHARE_RANGE, digest = id, reply = Some (clone tx) } ok => ok
          default => false
        }
        if queued then return
        meta.status = fs.Full
      }
    }
  }
  select {
    send tx meta _ => { }
    default => { }
  }
}

fn pages slot int, id std.fs.Digest, tx wchan std.fs.Reply, requests rchan std.fs.Page, dest Client, ready std.fs.Status, done wchan int -> int = {
  use std.fs
  var client = dest
  var meta = fs.Reply { status = ready }
  if ready == fs.Ok then meta = ranges.metadata id
  let admitted = meta.status == fs.Ok
  let size = load int meta.info.descriptor 8
  let manifest = try decode fs.Digest meta.info.descriptor[32..64]
  let sent = select {
    send tx meta ok => ok
    default => false
  }
  drop tx
  if sent && admitted && size > 0 then for var page in requests {
    servepage id size manifest fs.Ok page client
  }
  try send done slot
  0
}

-- One scoped inbox for an image-installed descriptor. Wait for an actual
-- byte fault before reading metadata or entering the shared transfer queue.
fn installed id std.fs.Digest, size int, requests rchan std.fs.Page, dest Client, mounted std.fs.Status -> int = {
  use std.fs
  var client = dest
  var state = if mounted == fs.Ok then fs.Missing else mounted
  var manifest = arr 32 byte
  for var page in requests {
    if mounted == fs.Ok && state != fs.Ok then {
      let meta = ranges.metadata id
      state = meta.status
      if state == fs.Ok then {
        if size != load int meta.info.descriptor 8 then state = fs.Damaged else manifest = try decode fs.Digest meta.info.descriptor[32..64]
      }
    }
    servepage id size manifest state page client
  }
  0
}

fn servepage id std.fs.Digest, size int, manifest std.fs.Digest, state std.fs.Status, page ref std.fs.Page, client ref Client = {
  use std.fs
  if page.offset < 0 || page.offset >= size || page.offset % ranges.CHUNK != 0 then {
    answerpage (clone page.reply) { status = fs.Invalid }
    return
  }
  var cached = fs.PageReply { status = state }
  if state == fs.Ok then {
    let found, digest, extent = ranges.entry manifest size page.offset
    cached.status = found
    if found == fs.Ok then cached = grantpage (ranges.key digest) extent
  }
  if cached.status == fs.Missing then queuepage id page.offset size (clone page.reply) client else answerpage (clone page.reply) cached
}

-- The session keeps receiving while the worker is suspended. Even a failed
-- transfer answers everyone who joined it, then the next touch can retry.
type Waiter = rec
  active bool,
  id std.fs.Digest,
  offset int,
  reply opt wchan std.fs.PageReply

-- Each retained reply occupies a G channel record. Four pending misses
-- leave room in the 64-record runtime for all eight sessions, incoming
-- attachments and the provider's transfer and completion channels.
global waiters arr 4 Waiter

fn queuepage id std.fs.Digest, offset int, size int, answer wchan std.fs.PageReply, client ref Client = {
  use std.fs
  var free = -1
  var fetching = false
  for i in 0..waiters.len {
    if waiters[i].active then {
      if waiters[i].offset == offset && blobs.same waiters[i].id id then fetching = true
    } else free = i
  }
  if free < 0 then {
    answerpage (clone answer) { status = fs.Full }
    return
  }
  waiters[free] = Waiter { true, id, offset, Some answer }
  if fetching then return
  var failed = fs.Reply { status = fs.Unavailable }
  if let work = client.out then {
    client.out = Some (clone work)
    let queued = select {
      send work Operation { op = PAGE, offset = offset, count = size, digest = id } ok => ok
      default => false
    }
    if queued then return
    failed.status = fs.Full
  }
  finishpage id offset failed
}

fn finishpage id std.fs.Digest, offset int, found ref std.fs.Reply = {
  for i in 0..waiters.len {
    let w = ref waiters[i]
    if !w.active || w.offset != offset || !blobs.same w.id id then continue
    if let reply = w.reply then {
      var answer = std.fs.PageReply { status = found.status }
      if found.status == std.fs.Ok then answer = grantpage found.info.blob found.count
      w.active = false
      w.reply = None
      answerpage reply answer
    }
  }
}

fn grantpage k std.fs.Digest, extent int -> std.fs.PageReply = {
  use std.fs
  let n, space = recordgrant k
  if n == -66 then return fs.PageReply { status = fs.Missing }
  if n < 0 then return fs.PageReply { status = status (blobs.failure n) }
  if n != extent then return fs.PageReply { status = fs.Damaged }
  fs.PageReply { space = space }
}

-- The fault owns a fresh depth-one reply. A closed or full endpoint takes
-- no resources and cannot keep the transfer worker waiting.
fn answerpage reply wchan std.fs.PageReply, answer std.fs.PageReply = {
  select {
    send reply answer _ => { }
    default => { }
  }
}
