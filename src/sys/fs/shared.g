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
  count int,
  digest std.fs.Digest,
  memory opt cap Memory,
  reply wchan std.fs.Reply,
  assigned opt Assignment

type Client = rec out opt wchan Operation

fn call client ref Client, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if let port = client.out then {
    client.out = Some (clone port)
    let reply, result = channel fs.Reply 1
    let digest = try decode fs.Digest q.data[0..32]
    if send port Operation { q.op, q.count, digest, q.memory, reply, None } then if let r = recv result then return r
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
  if let port = provider.out then {
    provider.out = Some (clone port)
    let output, replies = channel transfer.Offer 1
    let done, wait = channel bool 1
    if send port transfer.Open { upload = true, account = account, reply = output, done = wait } then if let received = recv replies then {
      var answer = received
      if let tx = answer.tx then if let rx = answer.rx then {
        var stream = std.quic.Stream { tx, rx }
        let result = transfer.upload stream pin
        let _ = send done true
        return result
      }
    }
  }
  blobs.Unavailable
}

fn exchange upload bool, pin ref blobs.Pin, provider ref Provider -> blobs.Status = {
  if upload then return put pin provider (arr 16 byte)
  if let port = provider.out then {
    provider.out = Some (clone port)
    return transfer.fetchpublic port pin.id ""
  }
  blobs.Unavailable
}

-- A public blob, by its Blob ID in q.digest. SHARE_PUT and SHARE_EXPORT keep
-- the q.count bytes of q.memory, which must be that blob, and SHARE_EXPORT
-- also uploads them. SHARE_FETCH gets a blob this instance lacks from the
-- provider. SHARE_MAP answers with a copy of one it has, SHARE_GRANT with
-- the Space its record is in, as a whole-body MAP does (mapbody), for the
-- caller to hand to the cell that maps it: no byte of the body is read
-- for it, the receipt saying the body was checked when it was kept, and the
-- store checks each block a cell reads. The receipt marks a blob as public.
-- A public blob is at most MAP_MAX bytes, what SHARE_MAP copies whole.
fn request q ref Operation, provider ref Provider -> std.fs.Reply = {
  use std.fs
  let id = q.digest
  var key = arr 40 byte
  store key 0 (load u64 "GRDNSHR1" 0)
  store key 8 id
  let receipt = sha256 key
  var value = arr 8 byte
  let found = recordread receipt 0 value
  let cached = found == 8 && blobs.same value "GRDNSHR1"
  if !cached && found != -66 then return fs.Reply { status = fs.Damaged }
  var pin = blobs.Pin { id = id }
  if q.op == fs.SHARE_EXPORT || q.op == fs.SHARE_PUT then {
    if q.count < 0 || q.count > MAP_MAX then return fs.Reply { status = fs.Invalid }
    if let mem = q.memory then {
      if let bytes = map mem then {
        if q.count > bytes.len then return fs.Reply { status = fs.Invalid }
        let descriptor = fs.blobinfo q.count 0 0 (sha256 bytes[0..q.count])
        if !blobs.same (sha256 descriptor) id then return fs.Reply { status = fs.Invalid }
        pin.descriptor = descriptor
        let saved = transfer.retain bytes[0..q.count] pin true
        if saved != blobs.Ok then return fs.Reply { status = status saved }
      } else return fs.Reply { status = fs.Full }
    } else return fs.Reply { status = fs.Invalid }
  } else if !cached then {
    if q.op != fs.SHARE_FETCH then return fs.Reply { status = fs.Missing }
    print "fs: public blob cache miss " (hex id) "\n"
  }
  if q.op == fs.SHARE_EXPORT || q.op != fs.SHARE_PUT && !cached then {
    let exchanged = exchange (q.op == fs.SHARE_EXPORT) pin provider
    if exchanged != blobs.Ok then return fs.Reply { status = status exchanged }
  }
  let checked = if q.op == fs.SHARE_GRANT then blobs.descriptor id id else blobs.pin id
  if checked.status != blobs.Ok then return fs.Reply { status = status checked.status }
  let descriptor = checked.pin.descriptor
  let length = load int descriptor 8
  var public = blobs.same descriptor[0..8] "GRDNBLB1" && length >= 0 && length <= MAP_MAX
  for i in 16..32 { if descriptor[i] != 0 then public = false }
  if !public then return fs.Reply { status = fs.Damaged }
  if q.op == fs.SHARE_MAP then return mapbytes fs.FileInfo { blob = id, descriptor = descriptor } 0 0
  if q.op == fs.SHARE_GRANT then return mapbody fs.FileInfo { blob = id, descriptor = descriptor }
  if !cached then {
    let kept = assets.marker receipt "GRDNSHR1"
    if kept != fs.Ok then return fs.Reply { status = kept }
    print "fs: verified public blob " length " bytes " (hex id) "\n"
  }
  fs.Reply { }
}
