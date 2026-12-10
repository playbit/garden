-- The cache owns GRDNCAC1 records. File journals, private uploads and
-- ciphertext recovery always seal their own records under the Blob ID.
type Origin = rec id std.fs.Digest, base buffer 1024 byte

global origins buffer Origin
global loaded bool
global receipts int

fn key i int -> std.fs.Digest = {
  var bytes = arr 16 byte
  store bytes 0 (load u64 "GRDNLOC1" 0)
  store bytes 8 i
  sha256 bytes
}

fn find id std.fs.Digest -> int = {
  for i in 0..origins.len { if blobs.same origins[i].id id then return i }
  -1
}

-- Each immutable entry names one verified descriptor at its publication
-- origin. A missing child at the next ordinal ends the directory.
fn restore -> blobs.Status = {
  if loaded then return blobs.Ok
  var bytes = arr 1064 byte
  loop {
    let k = key receipts
    let n = recordread k 0 bytes[0..0]
    if n == -66 then {
      loaded = true
      return blobs.Ok
    }
    if n < 0 then return blobs.failure n
    if n <= 40 || n > bytes.len || recordread k 0 bytes[0..n] != n then return blobs.Integrity
    var entry = Origin { id = try decode std.fs.Digest bytes[8..40] }
    for b in bytes[40..n] { push entry.base b }
    if blobs.same bytes[0..8] "GRDNLOC1" then push origins entry else if blobs.same bytes[0..8] "GRDNURL1" then {
      let i = find entry.id
      if i < 0 then return blobs.Integrity
      origins[i].base = entry.base
    } else return blobs.Integrity
    receipts = receipts + 1
  }
}

fn remember id std.fs.Digest, base str -> blobs.Status = {
  let ready = restore ()
  if ready != blobs.Ok then return ready
  if base.len == 0 || base.len > 1024 then return blobs.Integrity
  let i = find id
  if i >= 0 && blobs.same origins[i].base base then return blobs.Ok
  var bytes = arr 1064 byte
  store bytes 0 (if i < 0 then load u64 "GRDNLOC1" 0 else load u64 "GRDNURL1" 0)
  store bytes 8 id
  var entry = Origin { id = id }
  for j in 0..base.len {
    bytes[40 + j] = base[j]
    push entry.base base[j]
  }
  let n = 40 + base.len
  let start = recordstage n
  if start < 0 then return blobs.failure start
  let written = recordwrite 0 bytes[0..n]
  if written < 0 then {
    assert recordfinish "" == 0
    return blobs.failure written
  }
  let saved = recordfinish (key receipts)
  if saved < 0 then return blobs.failure saved
  if i < 0 then push origins entry else origins[i].base = entry.base
  receipts = receipts + 1
  blobs.Ok
}

global readers arr SESSIONS opt std.fs.Digest
global upload opt std.fs.Digest

-- Source replaces this complete inventory on attachment and after a pin
-- changes. In-progress installs add their assets before checking/fetching
-- them. Until the first complete inventory the cache stays closed to drops.
global inventoried bool

global programs buffer std.fs.Digest

fn holds q ref std.fs.Request -> std.fs.Status = {
  use std.fs
  if q.count < 0 || q.count > 16 * 60 || q.mode < 0 || q.mode > 1 then return fs.Invalid
  var ids = buffer fs.Digest
  if q.count != 0 then {
    if let mem = q.memory then {
      for i in 0..q.count {
        var id = arr 32 byte
        if !memread mem (32 * i) id then return fs.Invalid
        push ids id
      }
    } else return fs.Invalid
  }
  if q.mode == 0 then {
    programs = ids
    inventoried = true
  } else {
    for id in ids {
      var held = false
      for existing in programs { if blobs.same existing id then held = true }
      if !held then {
        if programs.len == 16 * 60 then {
          inventoried = false
          return fs.Full
        }
        push programs id
      }
    }
  }
  fs.Ok
}

-- The ordinary namespace owns file bodies (including dormant aliases),
-- ciphertext and offline/recovery records. Its ownership can predate the
-- cache. A replayed assignment can also be waiting for its local bytes.
fn evict id std.fs.Digest -> std.fs.Status = {
  use std.fs
  if !inventoried || !loaded || find id < 0 then return fs.Denied
  for held in programs { if blobs.same held id then return fs.Busy }
  for i in 0..SESSIONS {
    if let pinned = readers[i] then if blobs.same pinned id then return fs.Busy
  }
  if let pending = upload then if blobs.same pending id then return fs.Busy
  var empty = arr 1 byte
  if recordread id 0 empty[0..0] != -66 then return fs.Denied
  for saved in history { if blobs.same saved.info.blob id then return fs.Denied }
  for f in publication.facts {
    if f.fields.body.bytes.len == 64 && blobs.same (sha256 f.fields.body.bytes) id then return fs.Denied
  }
  let r = recorddrop (blobs.cachekey id)
  if r == -7 then return fs.Busy
  if r == -66 then return fs.Missing
  if r < 0 then return status (blobs.failure r)
  fs.Ok
}
