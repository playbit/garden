-- GRDNFIL8 records one plain body close, retaining the GRDNFIL7 identity
-- prefix. The group owns the bytes and is also its peer representation.
const HEADER int = 108

const LIMIT int = 96
const MAX int = HEADER + GENERATIONS * 24 + 255 + LIMIT

fn enabled -> bool = project && !membership.journal.current.pinned && !epoch_archive.active ()

fn valid magic str, size int -> bool = {
  if blobs.same magic "GRDNFIL7" then return size >= group_wire.HEADER
  if blobs.same magic "GRDNFIL9" then return enabled () && size >= HEADER + collection.TRAILER && size <= peer.MAX
  enabled () && size >= HEADER && size <= MAX && blobs.same magic "GRDNFIL8"
}

fn eligible f ref Handle, info ref std.fs.FileInfo, first int -> bool = {
  if !enabled () || f.spilled || f.size > LIMIT || f.fields != archive.BODY || info.kind.len != 0 then return false
  if let _ = info.alias then return false
  first == 0 || first == info.file
}

-- Every mounted group's known set already contains all its ancestors.
-- Visiting stamps newest first excludes redundant parents in either direction.
fn include seen view u64, i int -> bool = {
  let g = ref publication.groups[i]
  let bit = u64 1 << u64 (i % 64)
  if seen[i / 64] & bit != 0 then return false
  assert g.edit.context.len == 0 && g.known.len <= seen.len
  for j in 0..g.known.len { seen[j] = seen[j] | g.known[j] }
  seen[i / 64] = seen[i / 64] | bit
  true
}

fn parents ctx slice resolver.Stamp -> buffer std.fs.Token = {
  var seen = arr group_wire.WORDS u64
  var tips = buffer std.fs.Token
  for k in 0..ctx.len {
    let n = ctx.len - 1 - k
    let s = ctx[n]
    let i = if resolver.same s publication.groups[n].edit.stamp then n else resolver.groupof publication.groups s
    assert i >= 0
    if include seen i then push tips (publication.token s)
  }
  tips
}

fn install c ref publication.Command, saved ref Saved, ctx slice resolver.Stamp, body str, sync bool -> std.fs.Status = {
  assert enabled () && copies.rows.len == 1 && c.flags == int archive.BODY && saved.op == 0
  let row = ref copies.rows[0]
  assert body.len <= LIMIT && blobs.same (sha256 body) row.info.descriptor[32..64]
  var tips = buffer std.fs.Token
  if collection.active then {
    for t in c.deps { push tips t }
  } else {
    for t in parents ctx { push tips t }
  }
  var header = arr HEADER byte
  let tagged = collection.active && !c.link.plain
  store header 0 (load u64 (if tagged then "GRDNFIL9" else "GRDNFIL8") 0)
  store header 8 saved.request
  store header 24 filesystem
  store header 40 c.stamp
  store header 64 saved.grant
  store header 72 c.file
  store header 80 c.parent
  std.blit header[88..104] row.info.descriptor[16..32]
  store header 104 (u16 tips.len)
  header[106] = byte row.name.len
  header[107] = byte body.len
  var wire = buffer byte
  for b in header { push wire b }
  for k in 0..tips.len {
    var stamp = arr 24 byte
    store stamp 0 tips[tips.len - 1 - k]
    for b in stamp { push wire b }
  }
  for b in row.name { push wire b }
  saved.bodyoffset = wire.len
  for b in body { push wire b }
  if tagged then { for b in group_wire.trailer (ref c.link) 8 { push wire b } }
  let stage = cache.stage wire.len
  if stage < 0 then return status (blobs.failure stage)
  let wrote = cache.write 0 wire
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let k = key (history.len + 1)
  let commit = if sync then cache.finish k else cache.publish k
  if commit < 0 then return status (blobs.failure commit)
  std.fs.Ok
}

-- Reject unordered or redundant tips. A tip that is not installed is only
-- missing: its record can still arrive. Expand only their closure, leaving
-- every other local edit concurrent with this one.
fn expand bytes str, count int, ctx ref buffer resolver.Stamp -> std.fs.Status = {
  use std.fs
  var seen = arr group_wire.WORDS u64
  var next = resolver.Stamp { }
  for k in 0..count {
    let pos = (count - 1 - k) * 24
    let t = try decode fs.Token bytes[pos..pos + 24]
    var i = publication.groups.len - 1
    while i >= 0 && !fs.same t (publication.token publication.groups[i].edit.stamp) { i = i - 1 }
    if i < 0 then return fs.Missing
    if !include seen i then return fs.Damaged
    let s = publication.groups[i].edit.stamp
    if k > 0 && !resolver.later next s then return fs.Damaged
    next = s
  }
  let edit = resolver.expanded publication.groups { known = seen }
  for dep in edit.context { push ctx dep }
  fs.Ok
}

-- An edit can have seen Main's birth beside every record before its own.
fn unpack bytes str, c ref publication.Command, saved ref Saved, ctx ref buffer resolver.Stamp -> std.fs.Status = {
  use std.fs
  if bytes.len < HEADER || bytes.len > MAX || !enabled () then return fs.Damaged
  if !blobs.same bytes[0..8] "GRDNFIL8" && !blobs.same bytes[0..8] "GRDNFIL9" || !blobs.same bytes[24..40] filesystem then return fs.Damaged
  let count = int (load u16 bytes 104)
  let name = int bytes[106]
  let n = int bytes[107]
  let pos = HEADER + count * 24
  let offset = pos + name
  if n > LIMIT || offset + n != bytes.len then return fs.Damaged
  let parent = load int bytes 80
  let id = load int bytes 72
  if id < 1 || parent < 0 || (if parent == 0 then name != 0 else !resolver.names.component bytes[pos..offset]) then return fs.Damaged
  let known = expand bytes[HEADER..pos] count ctx
  if known != fs.Ok then return known
  let stamp = try decode fs.Token bytes[40..64]
  if stamp.serial < u64 ctx.len || stamp.epoch[0] | stamp.epoch[1] == 0 then return fs.Damaged
  for dep in ctx {
    if dep.replica[0] == stamp.epoch[0] && dep.replica[1] == stamp.epoch[1] && dep.seq & collection.CATALOG - 1 >= stamp.serial then return fs.Damaged
  }
  var body = buffer LIMIT byte
  for b in bytes[offset..bytes.len] { push body b }
  saved = Saved { request = try decode fs.RequestId bytes[8..24], grant = load int bytes 64, bodyoffset = offset }
  c = publication.Command { stamp = stamp, file = id, parent = parent, flags = int archive.BODY, inlinebody = Some body }
  let d = fs.blobinfo n (load int bytes 88) (load int bytes 96) (sha256 body)
  var row = copies.Row { parent = -1, info = fs.FileInfo { filesystem = filesystem, file = id, descriptor = d, blob = sha256 d } }
  for b in bytes[pos..offset] { push row.name b }
  trim copies.rows
  push copies.rows row
  fs.Ok
}

-- Pinned readers can still name an overwritten or deleted file's old body.
-- A save that advanced a branch also owns that entry's body, in the slots
-- from GENERATIONS on. The slot after those is Main's before its first save.
fn find id std.fs.Digest -> int = {
  if !project || blobs.same id (arr 32 byte) then return -1
  for j in 0..history.len {
    let i = history.len - j - 1
    if history[i].bodyoffset > 0 && blobs.same history[i].info.blob id then return i
    if history[i].branch != 0 && blobs.same history[i].entryblob id then return GENERATIONS + i
  }
  if blobs.same id collection.unsaved.id then 2 * GENERATIONS else -1
}

fn pinof i int -> blobs.Pin = {
  if i == 2 * GENERATIONS then return collection.unsaved
  if i >= GENERATIONS then return blobs.Pin { history[i - GENERATIONS].entryblob, history[i - GENERATIONS].entry, false }
  blobs.Pin { history[i].info.blob, history[i].info.descriptor, false }
}

fn read i int, offset int, dest view byte -> blobs.Status = {
  if i >= GENERATIONS then {
    let body = if i == 2 * GENERATIONS then revision.encode (buffer revision.TIPS std.fs.Token) else revision.single history[i - GENERATIONS].stamp
    if offset < 0 || offset > body.len || dest.len > body.len - offset then return blobs.Integrity
    std.blit dest body[offset..offset + dest.len]
    return blobs.Ok
  }
  let start = history[i].bodyoffset
  let d = history[i].info.descriptor
  let size = load int d 8
  if size < 0 || size > LIMIT || offset < 0 || offset > size || dest.len > size - offset then return blobs.Integrity
  var bytes = arr LIMIT byte
  let n = recordread (key (i + 1)) start bytes[0..size]
  if n < 0 then return blobs.failure n
  if n < start + size || !blobs.same (sha256 bytes[0..size]) d[32..64] then return blobs.Integrity
  std.blit dest bytes[offset..offset + dest.len]
  blobs.Ok
}

fn checked i int -> blobs.Result = {
  var empty = arr 1 byte
  let loaded = read i 0 empty[0..0]
  if loaded != blobs.Ok then return blobs.Result { status = loaded }
  blobs.Result { blobs.Ok, pinof i }
}

-- A whole MAP grants a Space. Give only the descriptor and body, never
-- the record that contains a grant, a filename and causal history.
fn materialize id std.fs.Digest -> blobs.Status = {
  let i = find id
  if i < 0 then return blobs.Ok
  let existing = blobs.verifyrecord id id
  if existing.status != blobs.Unavailable then return existing.status
  let d = (pinof i).descriptor
  let n = load int d 8
  var bytes = arr LIMIT byte
  if n < 0 || n > LIMIT then return blobs.Integrity
  let loaded = read i 0 bytes[0..n]
  if loaded != blobs.Ok then return loaded
  let start = blobs.begin n
  if start != blobs.Ok then return start
  let wrote = blobs.append bytes[0..n]
  if wrote != blobs.Ok then {
    blobs.discardstage false
    return wrote
  }
  (blobs.install blobs.Pin { id, d, false } false).status
}
