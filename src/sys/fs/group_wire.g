-- GRDNFIL7 is a local archive group. Dependencies name immutable authored
-- events, independently of the generation slot used to retain this record.
const HEADER int = 144

const WORDS int = (publication.GROUPS + 63) / 64

-- After the payload: the entry's parents, then branch, time, their count
-- and the payload's layout, 7 or 8.
fn trailer link ref collection.Link, form int -> buffer byte = {
  var wire = buffer byte
  for k in 0..link.parents.len {
    var bytes = arr 24 byte
    store bytes 0 link.parents[link.parents.len - 1 - k]
    for b in bytes { push wire b }
  }
  var last = arr collection.TRAILER byte
  store last 0 link.branch
  store last 8 link.time
  store last 16 (u32 link.parents.len)
  store last 20 (u32 form)
  for b in last { push wire b }
  wire
}

fn install c ref publication.Command, saved ref Saved, ctx slice resolver.Stamp, sync bool -> std.fs.Status = {
  if let body = c.inlinebody then return compact.install c saved ctx body sync
  var deps = buffer std.fs.Token
  let tagged = collection.active && !c.link.plain
  let tail = if tagged then trailer (ref c.link) 7 else buffer byte
  if collection.active then {
    for k in 0..c.deps.len { push deps c.deps[c.deps.len - 1 - k] }
  } else for dep in ctx {
    push deps (publication.token dep)
  }
  var header = arr HEADER byte
  store header 0 (load u64 (if tagged then "GRDNFIL9" else "GRDNFIL7") 0)
  store header 8 saved.request
  store header 24 filesystem
  store header 40 c.stamp
  store header 64 saved.grant
  store header 72 saved.op
  store header 80 c.file
  store header 88 c.parent
  store header 96 c.flags
  store header 104 c.prior
  store header 128 (u32 deps.len)
  store header 132 (u32 copies.rows.len)
  store header 136 (u32 c.removed.len)
  store header 140 (u32 c.name.len)
  var prefix = buffer byte
  for b in header { push prefix b }
  for stamp in deps {
    var wire = arr 24 byte
    store wire 0 stamp
    for b in wire { push prefix b }
  }
  for id in c.removed {
    var wire = arr 8 byte
    store wire 0 id
    for b in wire { push prefix b }
  }
  for b in c.name { push prefix b }
  var size = prefix.len + tail.len
  for i in 0..copies.rows.len { size = size + copy_wire.rowsize (ref copies.rows[i]) }
  let stage = cache.stage size
  if stage < 0 then return status (blobs.failure stage)
  var wrote = cache.write 0 prefix
  var pos = prefix.len
  for i in 0..copies.rows.len {
    if wrote < 0 then break
    var bytes = arr copy_wire.ROW_MAX byte
    let row = ref copies.rows[i]
    let n = copy_wire.rowsize row
    copy_wire.writerow row bytes
    wrote = cache.write pos bytes[0..n]
    pos = pos + n
  }
  if wrote >= 0 && tail.len != 0 then wrote = cache.write pos tail
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let k = key (history.len + 1)
  let commit = if sync then cache.finish k else cache.publish k
  if commit < 0 then return status (blobs.failure commit)
  std.fs.Ok
}

-- Mounted groups have no missing dependencies. Each ancestor must
-- precede its descendant on the wire, even after a different replay order.
-- Missing names a received group whose ancestor has yet to arrive.
fn unpack k str, size int, extent int, c ref publication.Command, saved ref Saved, ctx ref buffer resolver.Stamp -> std.fs.Status = {
  use std.fs
  var header = arr HEADER byte
  if size < HEADER then return fs.Damaged
  let read = archive.readexact k 0 header extent
  if read != fs.Ok then return read
  let branched = blobs.same header[0..8] "GRDNFIL9"
  if !blobs.same header[24..40] filesystem || !branched && !blobs.same header[0..8] "GRDNFIL7" then return fs.Damaged
  saved = Saved { request = try decode fs.RequestId header[8..24], grant = load int header 64, op = load int header 72 }
  c = publication.Command { stamp = try decode fs.Token header[40..64], file = load int header 80, parent = load int header 88, flags = load int header 96, prior = try decode fs.Token header[104..128] }
  let deps = int (load u32 header 128)
  let count = int (load u32 header 132)
  let members = int (load u32 header 136)
  let name = int (load u32 header 140)
  let n = deps * 24 + members * 8 + name
  if deps > publication.GROUPS || count > tree.FILES || members > tree.FILES || name > 255 || n > size - HEADER then return fs.Damaged
  var prefix = buffer byte
  for _ in 0..n { push prefix 0 }
  let variable = archive.readexact k HEADER prefix extent
  if variable != fs.Ok then return variable
  if branched then {
    let known = compact.expand prefix[0..deps * 24] deps ctx
    if known != fs.Ok then return known
  }
  var seen = arr WORDS u64
  var prior = resolver.Stamp { }
  for i in 0..(if branched then 0 else deps) {
    let token = try decode fs.Token prefix[24 * i..24 * i + 24]
    var slot = i
    if i >= publication.groups.len || !fs.same token (publication.token publication.groups[i].edit.stamp) then {
      slot = -1
      for j in 0..publication.groups.len {
        if fs.same token (publication.token publication.groups[j].edit.stamp) then {
          slot = j
          break
        }
      }
    }
    if slot < 0 then return fs.Missing
    let group = ref publication.groups[slot]
    let dep = group.edit.stamp
    if !resolver.later dep prior then return fs.Damaged
    if deps != publication.groups.len then {
      if group.edit.context.len != 0 || group.known.len > seen.len then return fs.Damaged
      for j in 0..group.known.len {
        if group.known[j] & seen[j] != group.known[j] then return fs.Damaged
      }
      let word = slot / 64
      seen[word] = seen[word] | u64 1 << u64 (slot % 64)
    }
    push ctx dep
    prior = dep
  }
  var removed = buffer int
  for i in 0..members { push removed (load int prefix (deps * 24 + i * 8)) }
  c.removed = removed
  c.name = prefix[n - name..n]
  trim copies.rows
  var pos = HEADER + n
  for _ in 0..count {
    let result, width = copy_wire.loadrow k pos size extent (c.parent == 0)
    if result != fs.Ok then return result
    pos = pos + width
  }
  if pos != size then return fs.Damaged
  fs.Ok
}

-- The rows a branched record's author saw, from exactly its context. False
-- if they do not give the revision the author replaced.
fn authored c ref publication.Command, ctx slice resolver.Stamp, base ref buffer resolver.Row -> bool = {
  var admitted = buffer resolver.Admission
  for i in 0..publication.groups.len {
    push admitted (if resolver.includes ctx publication.groups[i].edit.stamp then resolver.Ready else resolver.Pending)
  }
  var heads = buffer resolver.Head
  var work = resolver.Work { }
  if !resolver.snapshot 1 publication.groups publication.facts admitted base heads (ref work) then return false
  replaces c base heads
}

fn replaces c ref publication.Command, base view resolver.Row, heads view resolver.Head -> bool = {
  if std.fs.same c.prior (std.fs.any ()) then return true
  let i = resolver.rowof base (publication.file c.file)
  if i < 0 then return false
  let bodies = projection.alternatives heads c.file
  std.fs.same c.prior (projection.revision base[i] bodies)
}

-- The end of a branched record: the parents of its save from this offset,
-- then the fixed trailer.
type Trailer = rec
  branch int,
  time int,
  count int,
  form int,
  offset int

-- Read a branched record's trailer from its bytes or its stored record.
fn trailerof k str, size int, packet str, out ref Trailer -> std.fs.Status = {
  use std.fs
  var last = arr collection.TRAILER byte
  let end = size - last.len
  if end < 0 then return fs.Damaged
  if packet.len != 0 then std.blit last packet[end..size] else {
    let read = archive.readexact k end last size
    if read != fs.Ok then return read
  }
  out.branch = load int last 0
  out.time = load int last 8
  out.count = int (load u32 last 16)
  out.form = int (load u32 last 20)
  let count = out.count
  if out.branch < 0 || out.form != 7 && out.form != 8 || count > publication.GROUPS || 24 * count > end || out.branch == 0 != (count == 0) || count == 0 && out.time != 0 then return fs.Damaged
  out.offset = end - 24 * count
  fs.Ok
}

-- Complete the link with the parents, which are stored in reverse order.
fn link k str, size int, packet str, t ref Trailer, out ref collection.Link -> std.fs.Status = {
  use std.fs
  var wire = buffer byte
  for _ in 0..24 * t.count { push wire 0 }
  if packet.len != 0 then std.blit wire packet[t.offset..t.offset + wire.len] else if t.count != 0 then {
    let read = archive.readexact k t.offset wire size
    if read != fs.Ok then return read
  }
  var parents = buffer fs.Token
  for i in 0..t.count {
    push parents (try decode fs.Token wire[24 * (t.count - 1 - i)..24 * (t.count - i)])
  }
  out.branch = t.branch
  out.time = t.time
  out.parents = parents
  fs.Ok
}

-- A peer's record is staged without a key, or whole in packet if its
-- payload is inline. A replayed one is read under its key.
fn admit k str, size int, grant peer.Grant, packet str -> std.fs.Status = {
  use std.fs
  var c = publication.Command { }
  var saved = Saved { }
  var ctx = buffer resolver.Stamp
  var trail = Trailer { }
  var magic = arr 8 byte
  if packet.len != 0 then std.blit magic packet[0..8] else {
    let read = archive.readexact k 0 magic size
    if read != fs.Ok then return read
  }
  let branched = blobs.same magic "GRDNFIL9"
  var payload = size
  var small = packet.len != 0
  if branched then {
    let found = trailerof k size packet trail
    if found != fs.Ok then {
      if k.len == 0 && packet.len == 0 then { assert recordfinish "" == 0 }
      return found
    }
    payload = trail.offset
    small = trail.form == 8
  }
  var decoded = if small then compact.unpack packet[0..payload] c saved ctx else unpack k payload size c saved ctx
  if branched && decoded == fs.Ok then decoded = link k size packet trail c.link
  let receiving = k.len == 0
  if receiving && packet.len == 0 then { assert recordfinish "" == 0 }
  if decoded == fs.Missing && !receiving then return fs.Damaged
  if decoded != fs.Ok then return decoded
  if receiving then {
    if grant.pulling != 1 || saved.grant != grant.scope || c.stamp.epoch[0] != grant.author[0] || c.stamp.epoch[1] != grant.author[1] then return fs.Denied
    if c.parent != 0 then for row in copies.rows {
      if row.info.file < grant.first || row.info.file > grant.last then return fs.Denied
    }
  }
  if !branched && !collection.active then {
    var e = publication.event c.stamp ctx
    var base = publication.rows
    if ctx.len != publication.groups.len && !authored (ref c) ctx base then return fs.Damaged
    return publication.apply base e (ref c) (ref saved) receiving false
  }
  if !branched then {
    let entryctx = collection.mainctx ctx
    c.link = collection.Link { branch = fs.MAIN, parents = compact.parents entryctx, plain = true }
    let result = collection.admit ctx entryctx (ref c) (ref saved) receiving
    return if result == fs.Conflict || result == fs.Invalid then fs.Damaged else result
  }
  var wire = buffer byte
  for i in 0..trail.count {
    var bytes = arr 24 byte
    store bytes 0 c.link.parents[trail.count - 1 - i]
    for b in bytes { push wire b }
  }
  var entryctx = buffer resolver.Stamp
  let known = compact.expand wire trail.count entryctx
  if known != fs.Ok then return known
  let result = collection.admit ctx entryctx (ref c) (ref saved) receiving
  if result == fs.Conflict || result == fs.Invalid then fs.Damaged else result
}

-- A peer's complete record, already checked against its digest and grant.
fn receive g peer.Grant, bytes str -> std.fs.Status = {
  if blobs.same bytes[0..8] "GRDNFIL8" || blobs.same bytes[0..8] "GRDNFIL9" && load u32 bytes (bytes.len - 4) == 8 then return admit "" bytes.len g bytes
  let stage = cache.stage bytes.len
  if stage < 0 then return status (blobs.failure stage)
  let wrote = cache.write 0 bytes
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let before = publication.domains
  let result = admit "" bytes.len g ""
  if result != std.fs.Ok then publication.domains = before
  result
}

-- A record that names something the journal does not hold is damage here.
fn replay k std.fs.Digest, size int, magic str -> std.fs.Status = {
  use std.fs
  if !compact.valid magic size then return fs.Damaged
  var packet = buffer byte
  var form = arr 4 byte
  if blobs.same magic "GRDNFIL9" then {
    let read = archive.readexact k (size - 4) form size
    if read != fs.Ok then return read
  }
  if blobs.same magic "GRDNFIL8" || load u32 form 0 == 8 then {
    for _ in 0..size { push packet 0 }
    let read = archive.readexact k 0 packet size
    if read != fs.Ok then return read
  }
  let result = admit k size { } packet
  if result == fs.Missing then fs.Damaged else result
}
