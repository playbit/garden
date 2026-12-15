-- Exercise the explicit public interface on the named archive. One filesystem
-- and one ordinary source session live until this fixture VM is killed.
type Request = rec
  fsop int,
  id std.fs.Digest,
  offset int,
  length int,
  sequence byte,
  objects opt wchan sys.fs.transfer.Open,
  reply wchan bool

fn rangeserver m sys.fs.Mount -> int = {
  var mount = m
  sys.fs.run mount std.fs.Ok
  0
}

fn rangeseed s ref std.fs.Session, size int -> std.fs.Digest = {
  use std.fs
  let mem = try memcreate fs.WINDOW
  let data = try map mem
  if size == 0 then {
    let started = fs.call s { op = fs.SHARE_WRITE }
    assert started.status == fs.Ok
  }
  var pos = 0
  while pos < size {
    let n = if size - pos < fs.WINDOW then size - pos else fs.WINDOW
    for i in 0..n { data[i] = byte ((i + 17 * (pos / fs.WINDOW)) % 251) }
    for i in 0..64 { data[i] = byte (224 + pos / fs.WINDOW) }
    let wrote = fs.call s { op = fs.SHARE_WRITE, offset = pos, count = n, memory = Some (clone mem) }
    assert wrote.status == fs.Ok && wrote.count == n
    pos = pos + n
  }
  let sealed = fs.call s { op = fs.SHARE_PUT, count = size }
  assert sealed.status == fs.Ok
  sealed.info.blob
}

fn rangejob request ref Request, rangeclient ref std.fs.Session = {
  use std.fs
  let retained = request.fsop == fs.SHARE_EXPORT_RANGE && sys.fs.cache.find request.id >= 0
  if retained then {
    assert sys.fs.cache.oldest != sys.fs.cache.newest
    assert sys.fs.blobs.same sys.fs.cache.origins[sys.fs.cache.oldest - 1].id request.id
  } else if request.fsop == fs.SHARE_EXPORT_RANGE then {
    let id = rangeseed rangeclient request.length
    assert sys.fs.blobs.same request.id id
  }
  var q = fs.Request { op = request.fsop, offset = request.offset, count = request.length }
  store q.data 0 request.id
  var r = fs.call rangeclient q
  if retained then {
    assert r.status == fs.Ok
    assert sys.fs.blobs.same sys.fs.cache.origins[sys.fs.cache.newest - 1].id request.id
  }
  var digest = r.info.blob
  if let object = r.memory then {
    assert r.count > 0 && r.status == fs.Ok
    let bytes = try map object
    digest = sha256 bytes[0..r.count]
  } else assert r.count == 0
  if request.fsop == fs.SHARE_GRANT && r.status == fs.Missing then assert (sys.fs.blobs.pin request.id).status == sys.fs.blobs.Unavailable
  if let _ = r.space then panic "unexpected whole-blob grant"
  print "range reply " (int request.sequence) " " (load u32 (encode r.status) 0) " " r.count " " (sys.fs.shared.hex digest) "\n"
}


fn main = {
  use std.fs
  let _, requests = endpoint Request
  var request = try recv requests
  let _, normal = channel fs.Attach 1
  let source, attaches = channel fs.Attach 1
  var mount = sys.fs.Mount { root = normal, source = Some attaches, provider = request.objects, first = 2, last = 100 }
  mount.filesystem[0] = 1
  mount.epoch[0] = 1
  let owner = spawn coro rangeserver mount
  var root = fs.Root { source }
  let ready, session = fs.connect root fs.Ordinary (arr 32 byte) 0
  assert ready == fs.Ok
  var client = try session
  loop {
    rangejob request client
    try send request.reply true
    if let next = recv requests then request = next else break
  }
  drop owner
}
