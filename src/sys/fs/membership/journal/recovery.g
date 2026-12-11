-- A close lists publication IDs in wire order. Their signed logical clocks
-- put every dependency before its users, including edits from another writer.
type Group = rec clock u64, member epochs.Key

fn retained keeper ref std.vault.Link, head std.fs.Digest, member epochs.Key, plain ref buffer byte, clock ref u64 -> std.fs.Status = {
  use std.fs std.vault
  let k = groupkey current.fs member.digest
  var header = arr box.HEADER byte
  let n = recordread k 0 header
  if n < 0 then return status (blobs.failure n)
  if n < box.HEADER + 17 || n > box.WIRE_MAX then return fs.Damaged
  var cipher = buffer byte
  for _ in 0..n { push cipher 0 }
  let read = archive.readexact k 0 cipher n
  if read != fs.Ok then return read
  let opened = box.open keeper head current.fs head box.Group cipher plain
  if opened != vault.Ok then return if opened == vault.Invalid || opened == vault.Damaged then fs.Damaged else fs.Denied
  if plain.len < STATEMENT + SIG + 64 || !blobs.same (sha256 plain[0..STATEMENT]) member.digest then return fs.Damaged
  let h = try decode Statement plain[0..STATEMENT]
  if !blobs.same h.head head then return fs.Damaged
  let body = plain[STATEMENT + SIG..plain.len]
  let start = editoffset body (h.magic == statementmagic 1)
  if start < 0 then return fs.Damaged
  let e = try decode epoch_wire.Edit body[start..start + 56]
  if !fs.same member.publication (publication.token e.stamp) then return fs.Damaged
  clock = e.stamp.clock
  fs.Ok
}

-- The projection fixes the assigning statement for this exact file version.
-- New body facts consume signed locators in wire order, including copies.
fn bodyordinal saved epochs.Save, file int, expected std.fs.BlobInfo -> int = {
  var ordinal = 0
  for k in saved.start..saved.start + saved.count {
    let f = ref publication.facts[k]
    if f.fields.body.bytes.len == 0 || !resolver.same f.fields.body.stamp saved.edit.stamp then continue
    if f.id == file then return if blobs.same f.fields.body.bytes expected then ordinal else -1
    ordinal = ordinal + 1
  }
  -1
}

-- The pinned version selected this group while it was admitted. A
-- later close can withdraw it from new opens while this handle lives.
fn assignment keeper ref std.vault.Link, subject Subject, group std.fs.Digest, file int, expected std.fs.BlobInfo, out ref shared.Assignment -> std.fs.Status = {
  use std.fs
  for saved in epoch_archive.saves {
    if !blobs.same saved.key.digest group then continue
    let i = slot current saved.epoch
    if i < 0 then return fs.Denied
    if !current.history[i].complete || !blobs.same current.history[i].openedfor subject.id then {
      let opened = cachedroster keeper subject.recipient subject.id saved.epoch
      if opened != fs.Ok then return opened
    }
    let ordinal = bodyordinal saved file expected
    if ordinal < 0 then return fs.Damaged
    var signed = buffer byte
    var clock = u64 0
    let read = retained keeper saved.epoch saved.key signed clock
    if read != fs.Ok then return read
    let h = try decode Statement signed[0..STATEMENT]
    let body = signed[STATEMENT + SIG..signed.len]
    if !blobs.same (sha256 body) h.group then return fs.Damaged
    let first = if h.magic == statementmagic 1 then 8 else 0
    if ordinal >= load int body first then return fs.Damaged
    let pos = first + 8 + ordinal * 32
    out.id = try decode fs.Digest body[pos..pos + 32]
    out.expected = expected
    let got, domain = private_blob.keys keeper saved.epoch current.fs saved.epoch
    if got != std.vault.Ok then return fs.Denied
    out.domain = domain
    return fs.Ok
  }
  fs.Unavailable
}

-- A missing envelope leaves the gap pending without repeated decryption.
fn close keeper ref std.vault.Link, subject Subject, i int -> std.fs.Status = {
  use std.fs
  let head = current.history[i].head
  var ready = buffer epoch_wire.STATEMENTS Group
  for index in 0..current.history[i + 1].closed.len {
    let member = current.history[i + 1].closed[index]
    var present = false
    for saved in epoch_archive.saves {
      if epochs.same saved.key member && blobs.same saved.epoch head then present = true
    }
    if present then continue
    var empty = arr 1 byte
    let size = recordread (groupkey current.fs member.digest) 0 empty[0..0]
    if size < 0 then return status (blobs.failure size)
    push ready Group { member = member }
  }
  for index in 0..ready.len {
    var group = ready[index]
    var plain = buffer byte
    let read = retained keeper head group.member plain (ref group.clock)
    if read != fs.Ok then return read
    var j = index
    while j > 0 && ready[j - 1].clock > group.clock {
      ready[j] = ready[j - 1]
      j = j - 1
    }
    ready[j] = group
  }
  for group in ready {
    var signed = buffer byte
    var clock = u64 0
    let reread = retained keeper head group.member signed clock
    if reread != fs.Ok then return reread
    let checked, now = std.vault.fsstamp keeper subject.account.id subject.writer subject.recipient
    if checked != std.vault.Ok || !blobs.same now.revision subject.stamp.revision || !blobs.same now.selection subject.stamp.selection then return fs.Denied
    if current.forked || pending || !blobs.same current.history[i].openedfor subject.id then return fs.Denied
    var event = buffer byte
    let valid = statement current signed event
    if valid == fs.Unavailable then continue
    if valid != fs.Ok then return valid
    var remote = Saved { }
    let stored = epoch_archive.receive event remote true
    if stored != fs.Ok then return stored
  }
  fs.Ok
}

-- A local envelope can survive without its derived journal row. An
-- addressed historical wrap authorizes verification of that epoch's close.
fn recover keeper ref std.vault.Link, subject ref Subject -> std.fs.Status = {
  use std.fs
  if epoch_archive.fence != fs.Unavailable then return epoch_archive.fence
  if !current.pinned || current.forked || pending || current.count < 2 then return fs.Denied
  if !identify keeper subject then return fs.Denied
  let device = copy subject
  for i in 0..current.count - 1 {
    let head = current.history[i].head
    if !current.history[i].complete || !blobs.same current.history[i].openedfor device.id then {
      let opened = cachedroster keeper device.recipient device.id head
      if opened != fs.Ok then return opened
    }
    if blobs.same head epoch_archive.selected.head then {
      let applied = close keeper device i
      if applied != fs.Ok then return applied
      if epoch_archive.fence != fs.Unavailable then break
    }
  }
  epoch_archive.fence
}
