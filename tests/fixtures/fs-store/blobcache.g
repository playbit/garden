-- The fixture calls the same public-transfer worker as a source session.
-- Only the choice to drop one particular ID is private to the fixture.
const CACHE_PUBLISH byte = 14
const CACHE_FETCH byte = 15
const CACHE_DROP byte = 16
const CACHE_RETRY byte = 17
const CACHE_PREPARE byte = 18
const CACHE_SIZE int = 2097169
-- An extent, the index and the edit journal reserve whole changed blocks.
const PRESSURE_SIZE int = 12 * 1048576 + 17

fn publiccall op int, id std.fs.Digest, count int, client ref sys.fs.shared.Client -> std.fs.Reply = {
  var q = std.fs.Request { op = op, count = count }
  store q.data 0 id
  sys.fs.shared.call client q
}

fn cacheput seed int, size int, client ref sys.fs.shared.Client -> std.fs.Digest = {
  use sys.fs
  var bytes = arr 65536 byte
  assert fs.transfer.acquire ()
  var pos = 0
  while pos < size {
    let n = if size - pos < bytes.len then size - pos else bytes.len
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
  let size = load int valid.pin.descriptor 8
  assert size == CACHE_SIZE || size == PRESSURE_SIZE
}

const CACHE_FILL byte = 19
const CACHE_WRITE byte = 20
const CACHE_PINNED byte = 21
const CACHE_FULL byte = 22
const CACHE_REOPEN byte = 23
const CACHE_LOCAL byte = 24
const CACHE_TWO byte = 25
const FILE_SIZE int = 1048576

-- Fill an independent archive namespace down to the store's own refusal.
-- Raw filler records have no remote copy. The write under test goes through
-- an ordinary filesystem session on a clone of this stopped disk.
fn fill size int = {
  var bytes = arr 65536 byte
  for i in 0..bytes.len { bytes[i] = byte (1 + i % 251) }
  for i in 0..4096 {
    var label = arr 16 byte
    store label 0 size
    store label 8 i
    let start = recordstage size
    if start == -5 then return
    assert start == 0
    for j in 0..size / bytes.len { assert recordwrite (j * bytes.len) bytes == 0 }
    let r = recordfinish (sha256 label)
    if r == -5 || r == -67 then return
    assert r >= 0
  }
  panic "disposable disk exceeded fixture size"
}

fn localstatus id std.fs.Digest -> std.fs.Status = {
  var q = std.fs.Request { op = std.fs.SHARE_MAP }
  store q.data 0 id
  let reply = sys.fs.shared.read q
  reply.status
}

fn filewrite session ref std.fs.Session, size int -> std.fs.Status = {
  use std.fs
  let f = fs.open session "pressure-file" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  if f.status != fs.Ok then return f.status
  let mem = try memcreate FILE_SIZE
  let bytes = try map mem
  for i in 0..FILE_SIZE { bytes[i] = byte (1 + i % 251) }
  for chunk in 0..(size / FILE_SIZE) {
    let written, n = fs.writememory session f.file (chunk * FILE_SIZE) (clone mem) FILE_SIZE
    if written != fs.Ok then {
      fs.close session f.file fs.DISCARD (fsclient.noid ())
      return written
    }
    assert n == FILE_SIZE
  }
  (fs.close session f.file fs.SYNC (fsclient.id 1)).status
}

fn pressure op byte, mode byte = {
  use std.fs
  assert sys.fs.cache.origins.len == 2
  let a = sys.fs.cache.origins[0].id
  let b = sys.fs.cache.origins[1].id
  if op == CACHE_FILL then {
    fill 2097152
    fill 131072
    print "cache: reached disk admission limit\n"
    return
  }
  let out, inbox = channel fs.Attach 1
  let _ = spawn coro blobworker.mounted inbox
  var root = fs.Root { out }
  var session = fsclient.connected root
  let size = if op == CACHE_TWO || op == CACHE_REOPEN && mode == CACHE_TWO then 15 * FILE_SIZE else FILE_SIZE
  if op != CACHE_REOPEN then {
    -- A and B were fetched in that order. Open B first and then A on
    -- this boot too, retaining the oldest pin in the second case.
    var holds = arr 2 opt fs.Session
    var ids = arr 2 fs.Digest
    ids[0] = b
    ids[1] = a
    for i in 0..(if op == CACHE_WRITE then 0 else 2) {
      let ready, held = fs.pin root ids[i]
      assert ready == fs.Ok
      if op == CACHE_TWO || i == 1 && op == CACHE_PINNED then {
        if let p = held then drop p
      } else holds[i] = held
    }
    -- A session close is delivered by another coroutine. Observe its
    -- release before admitting the write, independently of scheduling.
    let expected = if op == CACHE_PINNED then 1 else if op == CACHE_FULL then 2 else 0
    var pins = 0
    for _ in 0..100 {
      pins = 0
      for lease in sys.fs.leases { if let _ = lease.payload then pins = pins + 1 }
      if pins == expected then break
      yield ()
    }
    assert pins == expected
    assert sys.fs.blobs.same sys.fs.cache.origins[sys.fs.cache.oldest - 1].id b
    let result = filewrite session size
    assert result == (if op == CACHE_FULL then fs.Full else fs.Ok)
    if op == CACHE_FULL then print "cache: write returned Full with both blobs pinned\n"
    else print "cache: write committed under pressure\n"
  } else {
    let opened = fs.open session "pressure-file" fs.READ (fs.any ())
    if mode == CACHE_FULL then { assert opened.status == fs.Missing } else {
      assert opened.status == fs.Ok
      let mapped, info, bytes = fs.mapping session opened.file
      assert mapped == fs.Ok && bytes.len == size && sys.fs.blobs.same (sha256 bytes) info.descriptor[32..64]
      for i in 0..size { assert bytes[i] == byte (1 + i % FILE_SIZE % 251) }
    }
    if mode == CACHE_WRITE || mode == CACHE_PINNED then assert sys.fs.cache.oldest == sys.fs.cache.newest && sys.fs.cache.oldest != 0
    if mode == CACHE_TWO then {
      assert sys.fs.cache.oldest == 0 && sys.fs.cache.newest == 0
      assert localstatus a == fs.Missing && localstatus b == fs.Missing
      print "cache: reopened both evicted, 15 MiB file intact\n"
      return
    }
    assert localstatus a == (if mode == CACHE_PINNED then fs.Missing else fs.Ok)
    assert localstatus b == (if mode == CACHE_WRITE then fs.Missing else fs.Ok)
    if mode != CACHE_PINNED then cachecheck a
    if mode != CACHE_WRITE then cachecheck b
    if mode == CACHE_WRITE then print "cache: reopened B evicted, A intact\n"
    if mode == CACHE_PINNED then print "cache: reopened A evicted, pinned B intact\n"
    if mode == CACHE_FULL then print "cache: reopened both intact, write absent\n"
  }
}

fn cachejob request ref blobworker.Request -> sys.fs.blobs.Status = {
  use sys.fs
  let work, jobs = channel fs.shared.Operation 1
  let _ = if request.op == CACHE_PUBLISH || request.op == CACHE_FETCH || request.op == CACHE_PREPARE || request.op == CACHE_RETRY then Some (spawn coro fs.shared.worker jobs fs.shared.Provider { request.objects }) else None
  var client = fs.shared.Client { Some work }
  let id = request.id
  var inventory = std.fs.Request { op = std.fs.SHARE_HOLDS }
  if request.op == CACHE_DROP then {
    -- A bad directory tail blocks retirement while the local body remains
    -- readable. The pending touch is replayed after the directory is repaired.
    let tail = fs.cache.key 2
    var scratch = arr 1 byte
    assert recordread tail 0 scratch[0..0] == -66
    assert recordstage 1 >= 0 && recordwrite 0 "x" >= 0 && recordfinish tail >= 0
    assert localstatus id == std.fs.Ok && !fs.cache.loaded
    assert localstatus id == std.fs.Ok && fs.cache.early.len == 1
    assert !fs.cache.inventoried
    assert recorddrop tail >= 0
  }
  if request.op == CACHE_WRITE then {
    assert !fs.cache.loaded && !fs.cache.inventoried
    var read = std.fs.Request { op = std.fs.SHARE_RANGE, offset = 13, count = 1 }
    store read.data 0 id
    var reply = fs.shared.call client read
    assert reply.status == std.fs.Ok && reply.count == 1
    let bytes = try map (try reply.memory)
    assert bytes[0] == 14
    assert fs.cache.loaded && !fs.cache.inventoried
    assert fs.blobs.same fs.cache.origins[fs.cache.newest - 1].id id
  }
  assert fs.cache.holds inventory == std.fs.Ok
  assert fs.cache.restore () == fs.blobs.Ok
  if request.op == CACHE_DROP then {
    assert fs.cache.early.len == 0 && fs.blobs.same fs.cache.origins[fs.cache.newest - 1].id id
  }
  if request.op == CACHE_LOCAL then {
    let found = localstatus id
    if found == std.fs.Ok then {
      cachecheck id
      print "cache: present " (fs.shared.hex id) "\n"
    } else {
      assert found == std.fs.Missing
      print "cache: missing " (fs.shared.hex id) "\n"
    }
  } else if request.op >= CACHE_FILL then {
    pressure request.op id[0]
  } else if request.op == CACHE_PUBLISH then {
    let sealed = cacheput (int id[0]) (if id[1] == 1 then PRESSURE_SIZE else CACHE_SIZE) client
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
    let local = cacheput 11 CACHE_SIZE client
    assert fs.cache.evict local == std.fs.Denied
    print "cache: prepared shared payload and local put\n"
  } else if request.op == CACHE_DROP then {
    let i = fs.cache.find id
    assert i >= 0 && fs.blobs.same fs.cache.origins[i].base "https://previous.invalid"
    -- Source adds an install hold before fetching. A settled inventory
    -- keeps it after install, and the next inventory releases it on drop.
    let mem = try memcreate 4096
    let bytes = try map mem
    store bytes 0 id
    for mode in 0..2 {
      var held = std.fs.Request { op = std.fs.SHARE_HOLDS, count = 1, mode = 1 - mode, memory = Some (clone mem) }
      assert fs.cache.holds held == std.fs.Ok && fs.cache.evict id == std.fs.Busy
    }
    assert fs.cache.holds inventory == std.fs.Ok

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
    assert fs.cache.oldest == 0 && fs.cache.newest == 0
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
      assert fs.blobs.same fs.cache.origins[fs.cache.newest - 1].id id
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
