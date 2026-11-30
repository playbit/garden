-- Transfer the source's physical rows and one payload per distinct blob.
-- Export never opens an alias target. A receiver treats all bytes as input.
const HEADER int = 64

const TAG int = 32

global domain std.fs.Digest

const LIMIT int = 16777216

fn firstblob index int -> bool = {
  let info = ref copies.rows[index].info
  if !std.fs.hasblob (copy info) then return false
  for i in 0..index { if blobs.same copies.rows[i].info.blob info.blob then return false }
  true
}

-- The recipient supplies the top name and never learns a grant root's
-- actual binding from this placeholder.
fn snapshot owner int, scope int, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if blobs.same domain (arr 32 byte) then return fs.Reply { status = fs.Denied }
  if fs.same q.expected (fs.any ()) || !copies.modevalid q.mode then return fs.Reply { status = fs.Invalid }
  if !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.CrossFilesystem }
  let slot = slot owner q.file
  if slot < 0 then return fs.Reply { status = fs.Stale }
  let f = ref files[slot]
  if f.mode != fs.READ then return fs.Reply { status = fs.Invalid }
  let source = current scope f true
  if source != fs.Ok then return fs.Reply { status = source }
  let allowed = copies.gather scope f.node f.generation q.mode
  if allowed != fs.Ok then return fs.Reply { status = allowed }
  push copies.rows[0].name 45
  var size = HEADER + TAG
  for i in 0..copies.rows.len {
    let n = if firstblob i then load int copies.rows[i].info.descriptor 8 else 0
    let width = copywire.rowsize (ref copies.rows[i])
    if n < 0 || n > blobs.CAPACITY - blobs.HEADER then return fs.Reply { status = fs.Damaged }
    if n > LIMIT - size - width then return fs.Reply { status = fs.Full }
    size = size + width + n
  }
  if let mem = memcreate ((size + 4095) / 4096 * 4096) then if let bytes = map mem then {
    store bytes 0 (load u64 "GRDNCPY1" 0)
    store bytes 8 filesystem
    store bytes 24 copies.rows.len
    store bytes 32 q.expected
    store bytes 56 q.mode
    var pos = HEADER
    for i in 0..copies.rows.len {
      let row = ref copies.rows[i]
      let width = copywire.rowsize row
      copywire.writerow row bytes[pos..pos + width]
      pos = pos + width
      if !firstblob i then continue
      var checked = blobs.pin row.info.blob
      if checked.status != blobs.Ok then return fs.Reply { status = status checked.status }
      if !blobs.same checked.pin.descriptor row.info.descriptor then return fs.Reply { status = fs.Damaged }
      let n = load int checked.pin.descriptor 8
      var offset = 0
      while offset < n {
        let amount = if n - offset < blobs.CHUNK then n - offset else blobs.CHUNK
        let read = blobs.read checked.pin offset bytes[pos..pos + amount]
        if read != blobs.Ok then return fs.Reply { status = status read }
        pos = pos + amount
        offset = offset + amount
      }
    }
    let tag = std.quic.crypto.hmac domain (sha256 bytes[0..pos])
    store bytes pos tag
    return fs.Reply { memory = Some (clone mem), count = size }
  }
  fs.Reply { status = fs.Full }
}

-- Hash the private stage. The sender may retain a writable mapping of
-- its gift, including while bytes are being copied.
fn retain info ref std.fs.FileInfo, payload str -> std.fs.Status = {
  use std.fs
  let existing = blobs.pin info.blob
  if existing.status == blobs.Ok then return fs.Ok
  if existing.status != blobs.Unavailable then return status existing.status
  let begun = blobs.begin payload.len
  if begun != blobs.Ok then return status begun
  var pos = 0
  while pos < payload.len {
    let end = if payload.len - pos < blobs.CHUNK then payload.len else pos + blobs.CHUNK
    let wrote = blobs.append payload[pos..end]
    if wrote != blobs.Ok then {
      blobs.discard ()
      return status wrote
    }
    pos = end
  }
  let size, digest = recordhash "" blobs.HEADER payload.len
  if size != blobs.HEADER + payload.len || !blobs.same digest info.descriptor[32..64] then {
    blobs.discard ()
    return fs.Damaged
  }
  let sealed = blobs.seal (load int info.descriptor 16) (load int info.descriptor 24)
  if sealed.status != blobs.Ok then {
    blobs.discard ()
    return status sealed.status
  }
  if !blobs.same sealed.pin.id info.blob then return fs.Damaged
  fs.Ok
}

fn unpack bytes str, mode int -> std.fs.Status = {
  use std.fs
  if bytes.len < HEADER || bytes.len > LIMIT || !blobs.same bytes[0..8] "GRDNCPY1" then return fs.Invalid
  var sourcefs = arr 16 byte
  for i in 0..16 { sourcefs[i] = bytes[8 + i] }
  let count = load int bytes 24
  if count < 1 || count > tree.NODES || u64 mode & u64 fs.COPY_SHALLOW != 0 && count != 1 then return fs.Invalid
  if !copies.room nextid count lastid then return fs.Full
  trim copies.rows
  var pos = HEADER
  for i in 0..count {
    if bytes.len - pos < copywire.ROW then return fs.Invalid
    let width = copywire.ROW + int (load u16 bytes (pos + 136)) + int (load u16 bytes (pos + 138))
    if width > copywire.ROW_MAX || width > bytes.len - pos then return fs.Invalid
    var wire = arr copywire.ROW_MAX byte
    for j in 0..width { wire[j] = bytes[pos + j] }
    if !copywire.readrow wire[0..width] sourcefs then return fs.Invalid
    pos = pos + width
    if firstblob i then {
      let n = load int copies.rows[i].info.descriptor 8
      if n < 0 || n > bytes.len - pos then return fs.Invalid
      let retained = retain (ref copies.rows[i].info) bytes[pos..pos + n]
      if retained != fs.Ok then return retained
      pos = pos + n
    }
  }
  if pos == bytes.len then fs.Ok else fs.Invalid
}

-- A gift can still have a writable mapping elsewhere. Verify and
-- parse the same private bytes before admitting the source's rows.
fn receive owner int, scope int, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  let i = slot owner q.file
  if i < 0 then return fs.Reply { status = fs.Stale }
  let f = ref files[i]
  if f.mode != fs.COPY_PREPARE || f.reservation.request.client != q.request.client || f.reservation.request.number != q.request.number then return fs.Reply { status = fs.Invalid }
  f.owner = 0
  let previous = receipt tree.nodes[scope].id q.request
  if previous != 0 then {
    if history[previous - 1].op != fs.COPY then return fs.Reply { status = fs.Conflict }
    return fs.Reply { info = history[previous - 1].info }
  }
  let allowed = tree.access scope f.parent
  if allowed != fs.Ok then return fs.Reply { status = allowed }
  let captured = tree.checktrace scope (ref f.prefix) f.generation
  if captured != fs.Ok then return fs.Reply { status = captured }
  if tree.nodes[f.parent].aliasversion > f.generation || tree.nodes[f.node].aliasversion > f.generation then return fs.Reply { status = fs.Conflict }
  var trace = tree.emptytrace ()
  let followed, parent, occupied, start = tree.walk scope f.parent f.path trace
  if followed != fs.Ok then return fs.Reply { status = followed }
  if parent != f.node || tree.endof f.path start != f.path.len then return fs.Reply { status = fs.Conflict }
  let access = copies.destcheck scope parent occupied f.reservation.mode
  if access != fs.Ok then return fs.Reply { status = access }
  let name = f.path[start..f.path.len]
  if occupied != f.reservation.occupied then return fs.Reply { status = fs.Conflict }
  var b = tree.nodes[parent].child
  while b != 0 {
    let entry = ref tree.bindings[b]
    if (entry.born > f.generation || entry.retired > f.generation) && blobs.same entry.name name then return fs.Reply { status = fs.Conflict }
    b = entry.sibling
  }
  if blobs.same domain (arr 32 byte) then return fs.Reply { status = fs.Denied }
  if q.count < HEADER + TAG || q.count > LIMIT then return fs.Reply { status = fs.Invalid }
  if let mem = q.memory then {
    let size = memsize mem
    if size < q.count || size > LIMIT then return fs.Reply { status = fs.Invalid }
    if let bytes = map mem then {
      if let localmem = memcreate ((q.count + 4095) / 4096 * 4096) then if let packet = map localmem then {
        for j in 0..q.count { packet[j] = bytes[j] }
        let end = q.count - TAG
        let tag = std.quic.crypto.hmac domain (sha256 packet[0..end])
        var different = byte 0
        for j in 0..TAG { different = different | tag[j] ^ packet[end + j] }
        if different != 0 || load int packet 56 != f.reservation.mode || !fs.same f.token (try decode fs.Token packet[32..56]) then return fs.Reply { status = fs.Denied }
        let loaded = unpack packet[0..end] f.reservation.mode
        if loaded != fs.Ok then return fs.Reply { status = loaded }
        return copies.publish scope parent occupied name f.reservation.mode q.request
      }
    }
    return fs.Reply { status = fs.Full }
  }
  fs.Reply { status = fs.Invalid }
}
