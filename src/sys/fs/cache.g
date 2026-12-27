-- The cache owns GRDNCAC1 records. File journals, private uploads and
-- ciphertext recovery always seal their own records under the Blob ID.
type Origin = rec
  id std.fs.Digest,
  base buffer 1024 byte,
  previous int,
  next int

global origins buffer Origin
global loaded bool
global receipts int
global oldest int
global newest int

fn key i int -> std.fs.Digest = {
  var bytes = arr 16 byte
  store bytes 0 (load u64 "GRDNGET1" 0)
  store bytes 8 i
  sha256 bytes
}

-- One-based links leave zero for an empty list. Restore appends resident records in
-- their durable ordinal order. An open moves its existing link to the tail.
fn appendlink i int = {
  origins[i].previous = newest
  origins[i].next = 0
  if newest == 0 then oldest = i + 1 else origins[newest - 1].next = i + 1
  newest = i + 1
}

fn unlink i int = {
  if origins[i].previous == 0 && oldest != i + 1 then return
  let before = origins[i].previous
  let after = origins[i].next
  if before == 0 then oldest = after else origins[before - 1].next = after
  if after == 0 then newest = before else origins[after - 1].previous = before
  origins[i].previous = 0
  origins[i].next = 0
}

fn promote id std.fs.Digest = {
  let i = find id
  if i < 0 || i + 1 == newest then return
  unlink i
  appendlink i
}

-- A healthy local read can succeed while an unrelated receipt is unreadable.
-- Coalesce those uses in order until the receipt directory can be restored.
global early buffer std.fs.Digest

fn touch id std.fs.Digest = {
  if loaded || restore () == blobs.Ok then {
    promote id
  } else {
    for i in 0..early.len {
      if blobs.same early[i] id then {
        for j in i..early.len - 1 { early[j] = early[j + 1] }
        early[early.len - 1] = id
        return
      }
    }
    push early id
  }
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
      for id in early { promote id }
      trim early
      return blobs.Ok
    }
    if n < 0 then return blobs.failure n
    if n <= 40 || n > bytes.len || recordread k 0 bytes[0..n] != n then return blobs.Integrity
    var entry = Origin { id = try decode std.fs.Digest bytes[8..40] }
    for b in bytes[40..n] { push entry.base b }
    if blobs.same bytes[0..8] "GRDNGET1" then {
      let size = recordread (blobs.cachekey entry.id) 0 bytes[0..0]
      if size < 0 && size != -66 then return blobs.failure size
      push origins entry
      if size >= 0 then appendlink (origins.len - 1)
    } else if blobs.same bytes[0..8] "GRDNURL1" then {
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
  store bytes 0 (if i < 0 then load u64 "GRDNGET1" 0 else load u64 "GRDNURL1" 0)
  store bytes 8 id
  var entry = Origin { id = id }
  for j in 0..base.len {
    bytes[40 + j] = base[j]
    push entry.base base[j]
  }
  let n = 40 + base.len
  let start = stage n
  if start < 0 then return blobs.failure start
  let written = write 0 bytes[0..n]
  if written < 0 then {
    assert recordfinish "" == 0
    return blobs.failure written
  }
  let saved = finish (key receipts)
  if saved < 0 then return blobs.failure saved
  if i < 0 then { push origins entry } else origins[i].base = entry.base
  receipts = receipts + 1
  blobs.Ok
}

global upload opt std.fs.Digest

-- Source replaces this complete inventory on attachment and after a pin
-- changes. In-progress installs add their assets before checking/fetching
-- them. Until the first complete inventory the cache stays closed to drops.
global inventoried bool

const PROGRAM_ASSETS int = 16 * 60

global programs buffer PROGRAM_ASSETS std.fs.Digest

fn holds q ref std.fs.Request -> std.fs.Status = {
  use std.fs
  if q.count < 0 || q.count > PROGRAM_ASSETS || q.mode < 0 || q.mode > 1 then return fs.Invalid
  var ids = buffer PROGRAM_ASSETS fs.Digest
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
    let result = restore ()
    if result != blobs.Ok then return status result
    programs = ids
    inventoried = true
  } else {
    for id in ids {
      var held = false
      for existing in programs { if blobs.same existing id then held = true }
      if !held then {
        if programs.len == PROGRAM_ASSETS then {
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
fn retire candidate int -> std.fs.Status = {
  use std.fs
  if !inventoried || !loaded || candidate < 0 || candidate >= origins.len then return fs.Denied
  let id = origins[candidate].id
  for held in programs { if blobs.same held id then return fs.Busy }
  for i in 0..SESSIONS {
    if !leases[i].retired then if let pinned = leases[i].payload then if blobs.same pinned id then return fs.Busy
  }
  if let pending = upload then if blobs.same pending id then return fs.Busy
  var empty = arr 1 byte
  if recordread id 0 empty[0..0] != -66 then return fs.Denied
  for i in 0..history.len { if blobs.same history[i].info.blob id then return fs.Denied }
  for i in 0..publication.facts.len {
    let f = ref publication.facts[i]
    if f.fields.body.bytes.len == 64 && blobs.same (sha256 f.fields.body.bytes) id then return fs.Denied
  }
  let r = recorddrop (blobs.cachekey id)
  if r == -7 then return fs.Busy
  if r < 0 && r != -66 then return status (blobs.failure r)
  unlink candidate
  if r == -66 then fs.Missing else fs.Ok
}

fn evict id std.fs.Digest -> std.fs.Status = retire (find id)

-- Pin checks, retirement and the refused primitive run without yielding.
-- Visit each receipt at most once, and retry after each successful drop.
fn reclaim cursor ref int -> bool = {
  for _ in 0..origins.len {
    let link = copy cursor
    if link == 0 then break
    cursor = origins[link - 1].next
    if retire (link - 1) == std.fs.Ok then return true
  }
  false
}

-- Cached copies go first. They can be fetched again.
fn retry action (fn -> int) -> int = {
  var cursor = oldest
  var closed = 0
  var enabled = inventoried || collection.active
  loop {
    let prior = recordretry (if enabled then 1 else 0)
    let result = action ()
    let _ = recordretry prior
    if result != -9 then return result
    enabled = inventoried && reclaim cursor || retention.reclaim closed
  }
}

fn edit slot int, off int, bytes str -> int = retry { recordedit slot off bytes }
fn editread slot int, off int, dst view byte -> int = retry { recordeditread slot off dst }
fn stage size int -> int = retry { recordstage size }
fn adopt slot int, size int -> int = retry { recordadopt slot size }
fn write off int, bytes str -> int = retry { recordwrite off bytes }

-- Whether everything published so far is durable. An owner that has just
-- started cannot tell what the one before it left queued.
global settled bool

fn finish key str -> int = {
  let n = retry { recordfinish key }
  if n > 0 then settled = true
  n
}

fn publish key str -> int = {
  let n = retry { recordpublish key }
  if n > 0 then settled = false
  n
}

-- Wait for the queued publications. A flush costs as much as a save.
fn settle = {
  if settled then return
  assert recordfinish "" >= 0
  settled = true
}

fn readstage off int, dst view byte -> int = retry { recordread "" off dst }

fn hashstep slot int, key str, off int, size int, state view byte -> int = retry {
  recordhashstep slot key off size state
}

fn hashstage off int, size int -> int, std.fs.Digest = {
  var digest = arr 32 byte
  let code = retry {
    let r, sum = recordhash "" off size
    digest = sum
    r
  }
  code, digest
}
