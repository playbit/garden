-- GRDNFIL7 is a local archive group. Dependencies name immutable authored
-- events, independently of the generation slot used to retain this record.
const HEADER int = 144

const WORDS int = (GENERATIONS + 63) / 64

fn install c ref publication.Command, saved ref Saved, ctx slice resolver.Stamp, sync bool -> std.fs.Status = {
  if let body = c.inlinebody then return compact.install c saved ctx body sync
  var header = arr HEADER byte
  store header 0 (load u64 "GRDNFIL7" 0)
  store header 8 saved.request
  store header 24 filesystem
  store header 40 c.stamp
  store header 64 saved.grant
  store header 72 saved.op
  store header 80 c.file
  store header 88 c.parent
  store header 96 c.flags
  store header 104 c.prior
  store header 128 (u32 ctx.len)
  store header 132 (u32 copies.rows.len)
  store header 136 (u32 c.removed.len)
  store header 140 (u32 c.name.len)
  var prefix = buffer byte
  for b in header { push prefix b }
  for dep in ctx {
    let stamp = publication.token dep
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
  var size = prefix.len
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
fn unpack k str, size int, c ref publication.Command, saved ref Saved, ctx ref buffer resolver.Stamp -> std.fs.Status = {
  use std.fs
  var header = arr HEADER byte
  if size < HEADER then return fs.Damaged
  let read = archive.readexact k 0 header size
  if read != fs.Ok then return read
  if !blobs.same header[24..40] filesystem || !blobs.same header[0..8] "GRDNFIL7" then return fs.Damaged
  saved = Saved { request = try decode fs.RequestId header[8..24], grant = load int header 64, op = load int header 72 }
  c = publication.Command { stamp = try decode fs.Token header[40..64], file = load int header 80, parent = load int header 88, flags = load int header 96, prior = try decode fs.Token header[104..128] }
  let deps = int (load u32 header 128)
  let count = int (load u32 header 132)
  let members = int (load u32 header 136)
  let name = int (load u32 header 140)
  let n = deps * 24 + members * 8 + name
  if deps > GENERATIONS || count > tree.NODES || members > tree.NODES || name > 255 || n > size - HEADER then return fs.Damaged
  if deps > publication.groups.len then return fs.Missing
  var prefix = buffer byte
  for _ in 0..n { push prefix 0 }
  let variable = archive.readexact k HEADER prefix size
  if variable != fs.Ok then return variable
  var seen = arr WORDS u64
  var prior = resolver.Stamp { }
  for i in 0..deps {
    let token = try decode fs.Token prefix[24 * i..24 * i + 24]
    var slot = i
    if !fs.same token (publication.token publication.groups[i].edit.stamp) then {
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
    let result, extent = copy_wire.loadrow k pos size (c.parent == 0)
    if result != fs.Ok then return result
    pos = pos + extent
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
  if std.fs.same c.prior (std.fs.any ()) then return true
  let i = resolver.rowof base (publication.file c.file)
  if i < 0 then return false
  let bodies = projection.alternatives heads c.file
  std.fs.same c.prior (projection.revision base[i] bodies)
}

fn admit k str, size int, grant peer.Grant, packet str -> std.fs.Status = {
  use std.fs
  var c = publication.Command { }
  var saved = Saved { }
  var ctx = buffer resolver.Stamp
  let decoded = if packet.len == 0 then unpack k size c saved ctx else compact.unpack packet c saved ctx
  let receiving = k.len == 0
  if receiving && packet.len == 0 then { assert recordfinish "" == 0 }
  if decoded == fs.Missing && !receiving then return fs.Damaged
  if decoded != fs.Ok then return decoded
  if receiving then {
    if grant.pulling != 1 || saved.grant != grant.scope || c.stamp.epoch[0] != grant.author[0] || c.stamp.epoch[1] != grant.author[1] then return fs.Denied
    if c.parent != 0 then for row in copies.rows {
      if row.info.file < grant.first || row.info.file > grant.last then return fs.Denied
    }
    if packet.len == 0 && peer.lacking () then return fs.Unavailable
  }
  var e = publication.event c.stamp ctx
  var base = publication.rows
  if ctx.len != publication.groups.len && !authored (ref c) ctx base then return fs.Damaged
  publication.apply base e (ref c) (ref saved) receiving receiving
}

fn replay k std.fs.Digest, size int, magic str -> std.fs.Status = {
  if blobs.same magic "GRDNFIL7" then return admit k size { } ""
  if !compact.valid magic size then return std.fs.Damaged
  var packet = buffer byte
  for _ in 0..size { push packet 0 }
  let read = archive.readexact k 0 packet size
  if read != std.fs.Ok then return read
  admit k size { } packet
}
