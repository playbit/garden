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

-- Source-pack slot payloads occupy one mapped Memory object (docs/source-pack.md).
const ASSET_MAX int = 4194304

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

fn request q ref Operation, provider ref Provider -> std.fs.Reply = {
  use std.fs
  if q.count < 0 || q.count > ASSET_MAX then return fs.Reply { status = fs.Invalid }
  let digest = q.digest
  let descriptor = fs.blobinfo q.count 0 0 digest
  var pin = blobs.Pin { sha256 descriptor, descriptor }
  var key = arr 40 byte
  store key 0 (load u64 "GRDNSHR1" 0)
  store key 8 pin.id
  let receipt = sha256 key
  var value = arr 8 byte
  let found = recordread receipt 0 value
  let cached = found == 8 && blobs.same value "GRDNSHR1"
  if !cached && found != -66 then return fs.Reply { status = fs.Damaged }
  if q.op == fs.SHARE_EXPORT then {
    if let mem = q.memory then {
      if let bytes = map mem then {
        if q.count > bytes.len then return fs.Reply { status = fs.Invalid }
        let saved = transfer.retain bytes[0..q.count] pin true
        if saved != blobs.Ok then return fs.Reply { status = status saved }
      } else return fs.Reply { status = fs.Full }
    } else return fs.Reply { status = fs.Invalid }
  } else if !cached then {
    if q.op != fs.SHARE_FETCH then return fs.Reply { status = fs.Missing }
    print "fs: public asset cache miss " (hex pin.id) "\n"
  }
  if q.op == fs.SHARE_EXPORT || !cached then {
    let exchanged = exchange (q.op == fs.SHARE_EXPORT) pin provider
    if exchanged != blobs.Ok then return fs.Reply { status = status exchanged }
  }
  let checked = blobs.pin pin.id
  if checked.status != blobs.Ok then return fs.Reply { status = status checked.status }
  if !blobs.same checked.pin.descriptor descriptor then return fs.Reply { status = fs.Damaged }
  if q.op == fs.SHARE_MAP then return mapbytes 0 fs.FileInfo { blob = pin.id, descriptor = descriptor } 0 0
  if !cached then {
    let kept = assets.marker receipt "GRDNSHR1"
    if kept != fs.Ok then return fs.Reply { status = kept }
    print "fs: verified public asset " q.count " bytes " (hex digest) "\n"
  }
  fs.Reply { }
}
