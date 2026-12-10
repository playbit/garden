-- Public exports use a descriptor with both times zero. A verified private
-- file, even one with those same times, does not confer an export receipt.
type Provider = rec out opt wchan transfer.Open

-- A private read binds the signed assignment to its open handle and admission head.
type Assignment = rec
  domain privateblob.Domain,
  id std.fs.Digest,
  expected std.fs.BlobInfo,
  owner int,
  file std.fs.Token,
  head std.fs.Digest

fn live a ref Assignment -> bool = {
  let i = slot a.owner a.file
  i >= 0 && files[i].hashstate == Hashing && authorized a.owner && !membership.journal.pending && !membership.journal.current.forked && epocharchive.fence == std.fs.Ok && blobs.same a.head epocharchive.selected.head
}

type Operation = rec
  op int,
  tag u64,
  offset int,
  count int,
  digest std.fs.Digest,
  memory opt cap Memory,
  reply wchan std.fs.Reply,
  assigned opt Assignment

type Client = rec out opt wchan Operation

-- A put that cannot start is told so now, not once the worker is free:
-- a seal keeps the worker for as long as its hash takes.
fn call client ref Client, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if q.op == fs.SHARE_RANGE && (q.offset < 0 || q.count < 0 || q.count > fs.WINDOW) then return fs.Reply { status = fs.Invalid }
  if q.op == fs.SHARE_MAP || q.op == fs.SHARE_GRANT || q.op == fs.SHARE_RANGE then {
    var local = read q
    if q.op != fs.SHARE_RANGE || local.status != fs.Missing then return local
  }
  if (q.op < fs.SHARE_EXPORT || q.op > fs.SHARE_WRITE) && q.op != fs.SHARE_RANGE && q.op != fs.SHARE_EXPORT_RANGE then return fs.Reply { status = fs.Denied }
  if q.op == fs.SHARE_WRITE && q.offset == 0 && transfer.taken () then return fs.Reply { status = fs.Busy }
  if let port = client.out then {
    client.out = Some (clone port)
    let reply, result = channel fs.Reply 1
    let digest = try decode fs.Digest q.data[0..32]
    if send port Operation { q.op, q.request.number, q.offset, q.count, digest, q.memory, reply, None } then if let r = recv result then return r
  }
  fs.Reply { status = fs.Unavailable }
}

fn recover client ref Client, assigned Assignment -> std.fs.Status = {
  if let port = client.out then {
    client.out = Some (clone port)
    let reply, result = channel std.fs.Reply 1
    if send port Operation { reply = reply, assigned = Some assigned } then if let r = recv result then return r.status
  }
  std.fs.Unavailable
}

-- One transfer worker owns the blob stream and its data stacks.
fn worker requests rchan Operation, dest Provider -> int = {
  var provider = dest
  for message in requests {
    var op = message
    let reply = clone op.reply
    var result = std.fs.Reply { status = std.fs.Denied }
    if let assigned = op.assigned then {
      var a = assigned
      if live a then {
        let opened = privateblob.openchecked (ref a.domain) a.id a.expected provider { live a }
        if live a then result.status = status opened.status
      }
    } else result = request op provider
    let _ = send reply result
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

-- SHARE_MAP and SHARE_GRANT read a public blob this instance has, by its
-- Blob ID in q.data, and wait for no transfer: the cache record exists only after the body
-- was checked and sealed, and the store checks each block a cell
-- reads. SHARE_MAP answers the blob's descriptor and a copy of the q.count
-- bytes at q.offset, at most a WINDOW, or the descriptor alone for a count
-- of zero. SHARE_GRANT answers with the Space the blob's record is in, as
-- a whole-body MAP does (mapbody), for the caller to hand to the cell that
-- maps it.
fn read q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  let id = try decode fs.Digest q.data[0..32]
  let found, info, cached = described id
  if found != fs.Ok then return fs.Reply { status = found }
  if q.op == fs.SHARE_GRANT then {
    let reply = mapbody info (if cached then blobs.cachekey id else id)
    if cached && reply.status == fs.Ok then cache.touch id
    return reply
  }
  if q.count == 0 then {
    if cached then cache.touch id
    return fs.Reply { info = info }
  }
  let reply = mapbytes info q.offset q.count cached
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
  if q.op == fs.SHARE_RANGE then return ranges.read q.digest q.offset q.count provider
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
      let result = ranges.publish pin provider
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
