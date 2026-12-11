-- Import a boot-authenticated transfer into an enrolled filesystem.
-- The session owns both private memory mappings during file-sized work.
type Request = rec
  file std.fs.Token,
  id std.fs.RequestId,
  selection std.fs.Digest,
  records int,
  first int,
  event int,
  objects int,
  signed int

fn ask gate ref membership.journal.Gate, grant int, request Request, memory cap Memory -> membership.journal.Verdict = {
  use membership.journal
  if gate.bound && !gate.retired then if let port = gate.out then {
    gate.out = Some (clone port)
    let answer, result = channel journal.Verdict 1
    if send port journal.Check { scope = grant, writing = true, owner = gate.owner, answer = answer, importing = Some request, scratch = Some memory } then if let v = recv result then return v
  }
  journal.Verdict { status = std.fs.Denied }
}

fn live owner int, request Request -> bool = {
  let i = slot owner request.file
  if i < 0 || !authorized owner || epoch_archive.records.len != request.records then return false
  let f = ref files[i]
  f.mode == std.fs.COPY_PREPARE && f.reservation.request.client == request.id.client && f.reservation.request.number == request.id.number && blobs.same f.membership epoch_archive.selected.head
}

fn authorize keeper ref std.vault.Link, subject membership.journal.Subject, owner int, grant int, request Request, stage str, out ref membership.journal.Verdict -> std.fs.Status = {
  use std.fs membership.journal std.vault
  if !blobs.same request.selection subject.stamp.selection || journal.mountedgrant subject grant true != fs.Ok then return fs.Denied
  if !live owner request || receipt grant request.id != 0 then return fs.Conflict
  let head = epoch_archive.selected.head
  if request.signed != 0 then {
    if request.signed < 1 || request.signed > stage.len then return fs.Invalid
    let key, working = vault.fsworking keeper head vault.GroupKey
    if key != vault.Ok then return fs.Denied
    let fresh = journal.writerstamp subject head grant keeper
    if fresh != fs.Ok then return fresh
    if !live owner request then return fs.Conflict
    var saved = Saved { op = fs.COPY, grant = grant, request = request.id, info = fs.FileInfo { file = request.first }, sync = true }
    var unused = private_blob.Staged { }
    return journal.storegroup working head stage[0..request.signed] saved (slot owner request.file) false unused
  }
  if request.event != 0 then {
    if request.event < 1 || request.event > epoch_wire.BYTES || request.objects < 0 || request.objects > epoch_wire.MEMBER_FACTS || request.event + request.objects * 32 > stage.len then return fs.Invalid
    var objects = buffer epoch_wire.MEMBER_FACTS fs.Digest
    for j in 0..request.objects {
      let pos = request.event + j * 32
      push objects (try decode fs.Digest stage[pos..pos + 32])
    }
    var signed = buffer byte
    let wrote = journal.signedgroup subject head epoch grant membership.IMPORT stage[0..request.event] objects keeper signed
    if wrote != fs.Ok then return wrote
    if !live owner request then return fs.Conflict
    var verified = buffer byte
    let valid = membership.statement journal.current signed verified
    if valid != fs.Ok then return valid
    let available = epoch_archive.prepare verified
    if available != fs.Ok then return available
    var saved = Saved { op = fs.COPY, grant = grant, request = request.id, info = fs.FileInfo { file = request.first } }
    let admissible = epoch_archive.checkreceipt saved
    epoch_archive.discard ()
    if admissible != fs.Ok then return admissible
    if let mem = memcreate ((signed.len + 4095) / 4096 * 4096) then if let bytes = map mem then {
      for j in 0..signed.len { bytes[j] = signed[j] }
      out.signed = signed.len
      out.proof = Some (clone mem)
      return fs.Ok
    }
    return fs.Full
  }
  let entry = try membership.access journal.current subject.id
  let status, domain = private_blob.keys keeper head filesystem head
  if status != vault.Ok then return fs.Denied
  if !live owner request then return fs.Conflict
  out.domain = domain
  out.first = if nextid < entry.first then entry.first else nextid
  out.last = if lastid < entry.last then lastid else entry.last
  out.stamp = fs.Token { membership.author filesystem subject.id epoch, request.file.serial }
  fs.Ok
}

-- The encrypted descriptor is followed by its ciphertext and chunk tags.
fn seal owner int, request Request, domain ref private_blob.Domain, inner std.fs.BlobInfo, payload str, output view byte -> std.fs.Status = {
  use std.fs
  var salt = arr 32 byte
  if !randombytes salt then return fs.Unavailable
  var c = private_blob.cipher domain salt true
  store c.aad 89 (sha256 inner)
  let count = private_blob.chunks payload.len
  for i in 0..count {
    if !live owner request then return fs.Conflict
    let off = i * private_blob.CHUNK
    let n = if payload.len - off < private_blob.CHUNK then payload.len - off else private_blob.CHUNK
    let start = private_blob.DESCRIPTOR + off + 16 * i
    let chunk = output[start..start + n + 16]
    for j in 0..n { chunk[j] = payload[off + j] }
    if !private_blob.chunk c i payload.len n chunk true then return fs.Damaged
    if i + 1 < count then yield ()
  }
  var revision = private_blob.Revision { inner, sha256 output[private_blob.DESCRIPTOR..output.len] }
  store output 0 (private_blob.encode domain salt revision)
  fs.Ok
}

fn proposal rows slice copies.Row, stamp std.fs.Token, first int, parent int, reservation copies.Reservation, grant int, stage view byte, request ref Request -> std.fs.Status = {
  use std.fs
  trim copies.rows
  for row in rows { push copies.rows row }
  copies.renumber first stamp
  var saved = Saved { op = fs.COPY, grant = grant, request = reservation.request }
  var command = publication.copycmd stamp parent reservation.occupied reservation.mode
  let domains = publication.domains
  var event = buffer byte
  let result = epoch_archive.proposal command saved (arr 32 byte) event
  publication.domains = domains
  if result != fs.Ok then return result
  if event.len == 0 || event.len > stage.len then return fs.Invalid
  for j in 0..event.len { stage[j] = event[j] }
  request.event = event.len
  fs.Ok
}

fn keep info ref std.fs.FileInfo, input str, wire str -> std.fs.Status = {
  let body = wire[private_blob.DESCRIPTOR..wire.len]
  var carrier = transfer.carrier (sha256 body) body.len
  let stored = transfer.retain body carrier true
  if stored != blobs.Ok then return status stored
  let desc = wire[0..private_blob.DESCRIPTOR]
  carrier = transfer.carrier (sha256 desc) desc.len
  let metadata = transfer.retain desc carrier true
  if metadata != blobs.Ok then return status metadata
  copy_transfer.retain info input
}

fn publish gate ref membership.journal.Gate, scope int, i int, name str, packet str -> std.fs.Reply = {
  use std.fs
  let f = ref files[i]
  let parent = f.node
  let reservation = f.reservation
  let grant = tree.nodes[scope].id
  if copies.rows.len > epoch_wire.MEMBER_FACTS - (if reservation.occupied >= 0 then 1 else 0) then return fs.Reply { status = fs.Full }
  if blobs.same copies.rows[0].info.filesystem filesystem && reservation.occupied >= 0 && copies.rows[0].info.file == tree.nodes[reservation.occupied].id then return fs.Reply { status = fs.Occupied }
  for row in copies.rows {
    if let to = row.info.alias then {
      if !blobs.same to.filesystem row.info.filesystem then return fs.Reply { status = fs.Denied }
      var included = false
      for candidate in copies.rows { if candidate.info.file == to.file then included = true }
      if !included then return fs.Reply { status = fs.Denied }
    }
  }
  var rows = buffer epoch_wire.MEMBER_FACTS copies.Row
  for row in copies.rows { push rows row }
  trim rows[0].name
  for c in name { push rows[0].name c }
  var extent = 0
  for row in rows {
    if row.offset == 0 then continue
    let n = private_blob.storedsize (load int row.info.descriptor 8)
    if n > blobs.CAPACITY - blobs.HEADER then return fs.Reply { status = fs.Full }
    extent = extent + private_blob.DESCRIPTOR + n
  }
  var request = Request { file = f.token, id = reservation.request, selection = gate.selection, records = epoch_archive.records.len }
  let scratchsize = epoch_wire.BYTES + 32 * epoch_wire.MEMBER_FACTS
  let memory = memcreate ((scratchsize + 4095) / 4096 * 4096)
  if let scratch = memory then if let stage = map scratch then {
    let keys = ask gate grant request (clone scratch)
    if keys.status != fs.Ok then return fs.Reply { status = keys.status }
    if !copies.room keys.first rows.len keys.last then return fs.Reply { status = fs.Full }
    let mem = memcreate (if extent == 0 then 4096 else (extent + 4095) / 4096 * 4096)
    if let m = mem then if let wire = map m then {
      var domain = keys.domain
      var pos = 0
      var ids = arr epoch_wire.MEMBER_FACTS fs.Digest
      for j in 0..rows.len {
        let b = ref rows[j]
        if b.offset == 0 then continue
        let info = ref b.info
        let n = load int info.descriptor 8
        let end = pos + private_blob.DESCRIPTOR + private_blob.storedsize n
        let prepared = seal gate.owner request domain info.descriptor packet[b.offset..b.offset + n] wire[pos..end]
        if prepared != fs.Ok then return fs.Reply { status = prepared }
        ids[j] = sha256 wire[pos..pos + private_blob.DESCRIPTOR]
        pos = end
      }
      if !live gate.owner request then return fs.Reply { status = fs.Conflict }
      let proposed = proposal rows keys.stamp keys.first parent reservation grant stage request
      if proposed != fs.Ok then return fs.Reply { status = proposed }
      for row in rows {
        if !fs.hasblob row.info then continue
        for j in 0..rows.len {
          if rows[j].offset != 0 && blobs.same row.info.blob rows[j].info.blob then {
            store stage (request.event + request.objects * 32) ids[j]
            request.objects = request.objects + 1
            break
          }
        }
      }
      request.first = keys.first
      var signed = ask gate grant request (clone scratch)
      if signed.status != fs.Ok then return fs.Reply { status = signed.status }
      pos = 0
      for j in 0..rows.len {
        let b = ref rows[j]
        if b.offset == 0 then continue
        if !live gate.owner request then return fs.Reply { status = fs.Conflict }
        let info = ref b.info
        let n = load int info.descriptor 8
        let end = pos + private_blob.DESCRIPTOR + private_blob.storedsize n
        let stored = keep info packet[b.offset..b.offset + n] wire[pos..end]
        if stored != fs.Ok then return fs.Reply { status = stored }
        pos = end
        if pos < extent then yield ()
      }
      request.signed = signed.signed
      if let proof = signed.proof then {
        let committed = ask gate grant request proof
        if committed.status != fs.Ok then return fs.Reply { status = committed.status }
      } else return fs.Reply { status = fs.Damaged }
      let saved = receipt grant reservation.request
      if saved == 0 then return fs.Reply { status = fs.Damaged }
      return fs.Reply { info = history[saved - 1].info }
    }
  }
  fs.Reply { status = fs.Full }
}
