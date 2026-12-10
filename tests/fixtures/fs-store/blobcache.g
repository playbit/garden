-- The fixture calls the same public-transfer worker as a source session.
-- Only the choice to drop one particular ID is private to the fixture.
const CACHE_PUBLISH byte = 14
const CACHE_FETCH byte = 15
const CACHE_DROP byte = 16
const CACHE_RETRY byte = 17
const CACHE_PREPARE byte = 18
const CACHE_SIZE int = 2097169

fn publiccall op int, id std.fs.Digest, count int, client ref sys.fs.shared.Client -> std.fs.Reply = {
  var q = std.fs.Request { op = op, count = count }
  store q.data 0 id
  sys.fs.shared.call client q
}

fn cacheput seed int, client ref sys.fs.shared.Client -> std.fs.Digest = {
  use sys.fs
  var bytes = arr 65536 byte
  assert fs.transfer.acquire ()
  var pos = 0
  while pos < CACHE_SIZE {
    let n = if CACHE_SIZE - pos < bytes.len then CACHE_SIZE - pos else bytes.len
    for i in 0..n { bytes[i] = byte (1 + (seed + pos + i) % 251) }
    assert recordedit fs.transfer.FETCH_SLOT (fs.blobs.HEADER + pos) bytes[0..n] >= 0
    pos = pos + n
  }
  fs.transfer.putting = fs.transfer.Putting { open = true, pos = pos }
  var r = publiccall std.fs.SHARE_PUT (arr 32 byte) pos client
  assert r.status == std.fs.Ok
  r.info.blob
}

fn copybytes seed int -> buffer byte = {
  var data = buffer byte
  for i in 0..CACHE_SIZE { push data (byte (1 + (seed + i) % 251)) }
  data
}

fn cachecheck id std.fs.Digest = {
  use sys.fs
  let valid = fs.blobs.verify (fs.blobs.cachekey id) id
  assert valid.status == fs.blobs.Ok
  assert load int valid.pin.descriptor 8 == CACHE_SIZE
}

fn cachejob request ref blobworker.Request -> sys.fs.blobs.Status = {
  use sys.fs
  let work, jobs = channel fs.shared.Operation 1
  let _ = if request.op == CACHE_PUBLISH || request.op == CACHE_FETCH || request.op == CACHE_PREPARE || request.op == CACHE_RETRY then Some (spawn coro fs.shared.worker jobs fs.shared.Provider { request.objects }) else None
  var client = fs.shared.Client { Some work }
  let id = request.id
  var inventory = std.fs.Request { op = std.fs.SHARE_HOLDS }
  assert fs.cache.holds inventory == std.fs.Ok
  assert fs.cache.restore () == fs.blobs.Ok
  if request.op == CACHE_PUBLISH then {
    let sealed = cacheput (int id[0]) client
    assert fs.cache.evict sealed == std.fs.Denied
    let exported = publiccall std.fs.SHARE_EXPORT sealed 0 client
    assert exported.status == std.fs.Ok
    assert fs.cache.find sealed < 0 && fs.cache.evict sealed == std.fs.Denied
    print "cache: exported " (fs.shared.hex sealed) "\n"
  } else if request.op == CACHE_PREPARE then {
    -- A receipted canonical body in an upgraded store remains the only
    -- copy after a repeated public put, including the empty blob.
    for n in 0..2 {
      let bytes = "x"[0..n]
      assert fs.blobs.begin n == fs.blobs.Ok
      if n != 0 then assert fs.blobs.append bytes == fs.blobs.Ok
      let canonical = fs.blobs.seal 0 0
      assert canonical.status == fs.blobs.Ok
      let mark = fs.shared.receiptof canonical.pin.id
      assert recordstage 8 >= 0 && recordwrite 0 "GRDNSHR1" >= 0 && recordfinish mark >= 0
      assert fs.transfer.acquire ()
      if n != 0 then assert recordedit fs.transfer.FETCH_SLOT fs.blobs.HEADER bytes >= 0
      fs.transfer.putting = fs.transfer.Putting { open = true, pos = n }
      let put = publiccall std.fs.SHARE_PUT (arr 32 byte) n client
      assert put.status == std.fs.Ok && fs.blobs.same put.info.blob canonical.pin.id
      assert (fs.blobs.verify (fs.blobs.cachekey put.info.blob) put.info.blob).status == fs.blobs.Unavailable
    }
    -- Leave the alternate base durable until the next fixture boot.
    let i = fs.cache.find id
    assert i >= 0
    assert fs.cache.remember id "https://previous.invalid" == fs.blobs.Ok
    assert fs.blobs.same fs.cache.origins[i].base "https://previous.invalid"
    -- Another file descriptor can name the same payload.
    -- Create its ordinary owner, then check both its full digest and bytes
    -- after retiring the independently owned cache manifest.
    var pin = (fs.blobs.verify (fs.blobs.cachekey id) id).pin
    pin.cached = true
    assert fs.blobs.begin CACHE_SIZE == fs.blobs.Ok
    var buf = arr 65536 byte
    var pos = 0
    while pos < CACHE_SIZE {
      let n = if CACHE_SIZE - pos < buf.len then CACHE_SIZE - pos else buf.len
      assert fs.blobs.read pin pos buf[0..n] == fs.blobs.Ok
      assert fs.blobs.append buf[0..n] == fs.blobs.Ok
      pos = pos + n
    }
    let other = fs.blobs.finish 1 2 true
    assert other.status == fs.blobs.Ok
    let local = cacheput 11 client
    assert fs.cache.evict local == std.fs.Denied
    print "cache: prepared shared payload and local put\n"
  } else if request.op == CACHE_DROP then {
    let i = fs.cache.find id
    assert i >= 0 && fs.blobs.same fs.cache.origins[i].base "https://previous.invalid"
    var grant = std.fs.Request { op = std.fs.SHARE_GRANT }
    store grant.data 0 id
    var reply = fs.shared.read grant
    if let held = reply.space then {
      assert fs.cache.evict id == std.fs.Busy
      drop held
    } else panic "missing cache mapping"
    let root, inbox = channel std.fs.Attach 1
    let _ = spawn coro blobworker.mounted inbox
    var service = std.fs.Root { root }
    let ready, pinned = std.fs.pin service id
    assert ready == std.fs.Ok
    if let held = pinned then {
      assert fs.cache.evict id == std.fs.Busy
      drop held
    } else panic "missing cache pin"
    var outcome = std.fs.Busy
    for _ in 0..100 {
      yield ()
      outcome = fs.cache.evict id
      if outcome != std.fs.Busy then break
    }
    assert outcome == std.fs.Ok
    let miss = fs.shared.read grant
    assert miss.status == std.fs.Missing
    let sum = sha256 (copybytes 0)
    let other = sha256 (std.fs.blobinfo CACHE_SIZE 1 2 sum)
    assert (fs.blobs.pin other).status == fs.blobs.Ok
    cachecheck (sha256 (std.fs.blobinfo CACHE_SIZE 0 0 (sha256 (copybytes 11))))
    print "cache: dropped selected ID; mapping, local put and shared file body checked\n"
  } else {
    var grant = std.fs.Request { op = std.fs.SHARE_GRANT }
    store grant.data 0 id
    let miss = fs.shared.read grant
    assert miss.status == std.fs.Missing
    let result = publiccall std.fs.SHARE_FETCH id 0 client
    if request.op == CACHE_RETRY then {
      let retry = fs.shared.read grant
      assert result.status != std.fs.Ok && retry.status == std.fs.Missing
      assert fs.blobs.same fs.cache.origins[fs.cache.find id].base "https://previous.invalid"
      print "cache: interrupted fetch left a local miss\n"
    } else {
      assert result.status == std.fs.Ok
      cachecheck id
      assert !fs.blobs.same fs.cache.origins[fs.cache.find id].base "https://previous.invalid"
      print "cache: fetched verified " (fs.shared.hex id) "\n"
    }
  }
  fs.blobs.Ok
}

fn main = {
  let _, requests = endpoint blobworker.Request
  for job in requests {
    var request = job
    let result = cachejob request
    try send request.reply result
  }
}
