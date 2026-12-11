-- The shared transfer worker owns this window. Network operations can yield,
-- so neither the filesystem record stage nor the writers' scratch can hold it.
const CHUNK int = 2097152

const MAX_CHUNKS int = CHUNK / 32

global window arr CHUNK byte

fn count size int -> int = if size == 0 then 0 else 1 + (size - 1) / CHUNK

-- Publish ordered chunks, then the manifest, then the descriptor. Every
-- step uses the same v1 PUT, whose raw body is readable by its SHA-256.
fn publish pin ref blobs.Pin, provider ref shared.Provider, retained (fn int) -> std.fs.Reply = {
  use std.fs
  let size = load int pin.descriptor 8
  let chunks = count size
  if chunks > MAX_CHUNKS then return fs.Reply { status = fs.Full }
  var manifest = buffer byte
  var epoch = 0
  var desc = arr 64 byte
  store desc 0 (load u64 "GRDNBLB2" 0)
  store desc 8 size
  for i in 0..chunks + 2 {
    var n = 64
    if i < chunks then {
      let pos = i * CHUNK
      n = if size - pos < CHUNK then size - pos else CHUNK
      var used = 0
      while used < n {
        let step = if n - used < blobs.CHUNK then n - used else blobs.CHUNK
        let got = blobs.read pin (pos + used) window[used..used + step]
        if got != blobs.Ok then return fs.Reply { status = status got }
        used = used + step
      }
    } else if i == chunks then {
      n = manifest.len
      for j in 0..n { window[j] = manifest[j] }
    } else store window 0 desc
    let digest = sha256 window[0..n]
    var carrier = transfer.carrier digest n
    let sent = shared.putobject carrier provider (arr 16 byte) epoch { pos dst =>
      for j in 0..dst.len { dst[j] = window[pos + j] }
      blobs.Ok
    }
    if sent != blobs.Ok then return fs.Reply { status = status sent }
    retained (i + 1)
    if i < chunks then for b in digest { push manifest b }
    if i == chunks then store desc 32 digest
  }
  let id = sha256 desc
  var cached = metadata id
  if cached.status != fs.Missing then return cached
  let saved = save (key id) desc
  if saved != blobs.Ok then return fs.Reply { status = status saved }
  fs.Reply { info = fs.FileInfo { blob = id, descriptor = desc } }
}

fn key id std.fs.Digest -> std.fs.Digest = {
  var input = arr 40 byte
  store input 0 (load u64 "GRDNRNG2" 0)
  store input 8 id
  sha256 input
}

-- The record is the verified object. A missing key is the only cache miss.
-- On a hit the store authenticates the blocks touched by recordread.
fn ensure id std.fs.Digest, size int, provider ref shared.Provider, base ref buffer 1024 byte -> blobs.Status = {
  let k = key id
  let present = recordread k 0 window[0..0]
  if present >= 0 then return if present == size then blobs.Ok else blobs.Integrity
  if present != -66 then return blobs.failure present
  if let port = provider.out then {
    provider.out = Some (clone port)
    var offer = transfer.object port id size base
    if offer.status != blobs.Ok then return offer.status
    if offer.base.len == 0 || base.len != 0 && !blobs.same base offer.base then return blobs.Integrity
    if base.len == 0 then for b in offer.base { push base b }
    if let input = offer.body then {
      let got = transfer.receivebody input size { pos bytes =>
        for j in 0..bytes.len { window[pos + j] = bytes[j] }
        blobs.Ok
      }
      if got != blobs.Ok then return got
      if !blobs.same id (sha256 window[0..size]) then return blobs.Integrity
      return save k window[0..size]
    }
  }
  blobs.Unavailable
}

fn save k std.fs.Digest, bytes str -> blobs.Status = {
  let stage = cache.stage bytes.len
  if stage < 0 then return blobs.failure stage
  let wrote = cache.write 0 bytes
  if wrote < 0 then {
    assert recordfinish "" == 0
    return blobs.failure wrote
  }
  let saved = cache.finish k
  return if saved < 0 then blobs.failure saved else blobs.Ok
}

-- Read an authenticated cached descriptor without waiting behind a payload fetch.
fn metadata id std.fs.Digest -> std.fs.Reply = {
  use std.fs
  var d = arr 64 byte
  let stored = recordread (key id) 0 d
  if stored == -66 then return fs.Reply { status = fs.Missing }
  if stored < 0 then return fs.Reply { status = status (blobs.failure stored) }
  if stored != 64 || !blobs.same id (sha256 d) then return fs.Reply { status = fs.Damaged }
  let size = load int d 8
  if size < 0 || load int d 16 != 0 || load int d 24 != 0 then return fs.Reply { status = fs.Damaged }
  if size == 0 && !blobs.same d[32..64] (sha256 "") then return fs.Reply { status = fs.Damaged }
  if blobs.same d[0..8] "GRDNBLB1" then return fs.Reply { status = fs.Invalid }
  if !blobs.same d[0..8] "GRDNBLB2" then return fs.Reply { status = fs.Damaged }
  let chunks = count size
  if chunks > MAX_CHUNKS then return fs.Reply { status = fs.Full }
  fs.Reply { info = fs.FileInfo { blob = id, descriptor = d } }
}

fn read id std.fs.Digest, offset int, length int, provider ref shared.Provider, page bool -> std.fs.Reply = {
  use std.fs
  var base = buffer 1024 byte
  let meta = ensure id 64 provider base
  if meta != blobs.Ok then return fs.Reply { status = status meta }
  var described = metadata id
  if described.status != fs.Ok then return fs.Reply { status = described.status }
  let info = described.info
  let d = info.descriptor
  let size = load int d 8
  if page && length != size then return fs.Reply { status = fs.Damaged }
  let chunks = count size
  let manifest = try decode fs.Digest d[32..64]
  if length == 0 || offset >= size then return fs.Reply { info = info }
  let listed = ensure manifest (32 * chunks) provider base
  if listed != blobs.Ok then return fs.Reply { status = status listed }
  let n = if size - offset < length then size - offset else length
  if page then {
    let found, k, extent = verified manifest size offset provider base
    if found != fs.Ok then return fs.Reply { status = found }
    return fs.Reply { count = extent, info = fs.FileInfo { blob = k } }
  }
  if let mem = memcreate ((n + 4095) / 4096 * 4096) then {
    var pos = offset
    while pos < offset + n {
      let found, k, extent = verified manifest size pos provider base
      if found != fs.Ok then return fs.Reply { status = found }
      let boundary = pos / CHUNK * CHUNK + extent
      let end = if offset + n < boundary then offset + n else boundary
      while pos < end {
        let step = if end - pos < blobs.CHUNK then end - pos else blobs.CHUNK
        let copied = archive.readexact k (pos % CHUNK) window[0..step] extent
        if copied != fs.Ok then return fs.Reply { status = copied }
        if !memwrite mem (pos - offset) window[0..step] then return fs.Reply { status = fs.Full }
        pos = pos + step
      }
    }
    return fs.Reply { info = info, count = n, memory = Some (clone mem) }
  }
  fs.Reply { status = fs.Full }
}

-- Only a known v2 descriptor can be installed. Each successful object is
-- durable independently, including when a later chunk fails.
-- Check the store blocks too when reusing a previously verified object.
-- The verified records are immutable and outside cache reclamation. A
-- slow worker can finish after Source times out; its next Add can use
-- this completion record without scanning the payload a second time.
fn install id std.fs.Digest, provider ref shared.Provider -> std.fs.Reply = {
  use std.fs
  var meta = metadata id
  if meta.status != fs.Ok then return fs.Reply { status = meta.status }
  let size = load int meta.info.descriptor 8
  if size == 0 then return fs.Reply { info = meta.info }
  var name = arr 40 byte
  store name 0 (load u64 "GRDNALL1" 0)
  store name 8 id
  let complete = sha256 name
  var stamp = arr 32 byte
  let existing = recordread complete 0 stamp
  if existing >= 0 then {
    if existing != 32 || !blobs.same stamp id then return fs.Reply { status = fs.Damaged }
    return fs.Reply { info = meta.info }
  }
  if existing != -66 then return fs.Reply { status = status (blobs.failure existing) }
  let chunks = count size
  let manifest = try decode fs.Digest meta.info.descriptor[32..64]
  var base = buffer 1024 byte
  let listed = ensure manifest (32 * chunks) provider base
  if listed != blobs.Ok then return fs.Reply { status = status listed }
  for i in 0..chunks {
    let found, k, extent = verified manifest size (i * CHUNK) provider base
    if found != fs.Ok then return fs.Reply { status = found }
    let read = archive.readexact k 0 window[0..extent] extent
    if read != fs.Ok then return fs.Reply { status = read }
    yield ()
  }
  let saved = save complete id
  if saved != blobs.Ok then return fs.Reply { status = status saved }
  meta
}

fn verified manifest std.fs.Digest, size int, pos int, provider ref shared.Provider, base ref buffer 1024 byte -> std.fs.Status, std.fs.Digest, int = {
  let found, digest, extent = entry manifest size pos
  if found != std.fs.Ok then return found, digest, 0
  let got = ensure digest extent provider base
  status got, key digest, extent
}

-- Both a cache hit and a fetch select the digest from the verified manifest.
fn entry manifest std.fs.Digest, size int, pos int -> std.fs.Status, std.fs.Digest, int = {
  let i = pos / CHUNK
  var digest = arr 32 byte
  let n = recordread (key manifest) (32 * i) digest
  if n == -66 then return std.fs.Missing, digest, 0
  if n < 0 then return status (blobs.failure n), digest, 0
  if n != 32 * count size then return std.fs.Damaged, digest, 0
  let left = size - i * CHUNK
  std.fs.Ok, digest, if left < CHUNK then left else CHUNK
}
