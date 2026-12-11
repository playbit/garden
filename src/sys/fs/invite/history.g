-- Descriptors in the signed close are ordered by publication ID. Send their
-- encrypted groups in dependency order so the reader can admit one at a time.
const LIMIT int = keys.MAX + epoch_wire.STATEMENTS * (4 + membership.box.WIRE_MAX)

type Frame = rec size u32, id std.fs.Digest
type Item = rec frame Frame, clock u64
type Inventory = rec groups buffer epoch_wire.STATEMENTS Frame, next int

const FRAME_BYTES int = 36

fn decodeinventory plain str, length int, inventory ref Inventory -> bool = {
  if plain.len < 4 then return false
  let count = int (load u32 plain 0)
  if count > epoch_wire.STATEMENTS || plain.len != 4 + count * FRAME_BYTES then return false
  var bytes = 0
  for i in 0..count {
    let pos = 4 + i * FRAME_BYTES
    let frame = try decode Frame plain[pos..pos + FRAME_BYTES]
    let size = int frame.size
    if size < membership.box.HEADER + 17 || size > membership.box.WIRE_MAX then return false
    push inventory.groups frame
    bytes = bytes + 4 + size
  }
  bytes == length
}

-- A signed close fixes the exact members of a prior epoch. At the current
-- head each admitted group carries its own authorized writer signature.
fn members epoch int, out ref buffer epoch_wire.STATEMENTS epochs.Key = {
  use membership.journal
  if epoch + 1 < journal.current.count then {
    for member in journal.current.history[epoch + 1].closed { push out member }
  } else {
    let head = journal.current.history[epoch].head
    for saved in epoch_archive.saves {
      if blobs.same saved.epoch head && epochs.contains epoch_archive.selected.admitted saved.key then push out saved.key
    }
  }
}

fn plan items ref buffer epoch_wire.STATEMENTS Item -> int = {
  use membership.journal
  var total = 0
  for epoch in 0..journal.current.count {
    let floor = journal.current.history[epoch].head
    let start = items.len
    var included = buffer epoch_wire.STATEMENTS epochs.Key
    members epoch included
    for member in included {
      var found = false
      for saved in epoch_archive.saves {
        if !blobs.same floor saved.epoch || !epochs.same saved.key member then continue
        let key = journal.groupkey journal.current.fs member.digest
        var probe = arr 1 byte
        let size = recordread key 0 probe[0..0]
        if size < membership.box.HEADER + 17 || size > membership.box.WIRE_MAX then return -1
        let item = Item { Frame { u32 size, member.digest }, saved.edit.stamp.clock }
        if items.len == epoch_wire.STATEMENTS then return -1
        push items item
        var i = items.len - 1
        while i > start && items[i - 1].clock > item.clock {
          items[i] = items[i - 1]
          i = i - 1
        }
        items[i] = item
        total = total + 4 + size
        found = true
        break
      }
      if !found then return -1
    }
  }
  total
}

fn sendbytes p ref Port, bytes str -> bool = {
  var pos = 0
  while pos < bytes.len {
    let n = if bytes.len - pos > 3000 then 3000 else bytes.len - pos
    var chunk = arr 3002 byte
    store chunk 0 (u16 n)
    for i in 0..n { chunk[i + 2] = bytes[pos + i] }
    if !reply p 0 chunk[0..n + 2] then return false
    pos = pos + n
  }
  true
}

fn sendgroups p ref Port, keeper ref std.vault.Link, self membership.journal.Subject, items slice Item -> bool = {
  use membership.journal
  let head = journal.current.history[journal.current.count - 1].head
  for item in items {
    var sealed = buffer byte
    let size = int item.frame.size
    if !keys.loadrecord (journal.groupkey journal.current.fs item.frame.id) size sealed || sealed.len != size then return false
    if journal.writerstamp self head 1 keeper != std.fs.Ok then return false
    if !sendbytes p (encode item.frame.size) || !sendbytes p sealed then return false
  }
  true
}

fn receive p ref Port, keeper ref std.vault.Link, self membership.journal.Subject, epoch int, inventory ref Inventory -> bool = {
  use membership.journal std.fs
  let floor = journal.current.history[epoch].head
  let closed = epoch + 1 < journal.current.count
  var required = buffer epoch_wire.STATEMENTS epochs.Key
  if closed then for member in journal.current.history[epoch + 1].closed { push required member }
  var seen = buffer epoch_wire.STATEMENTS fs.Digest
  while if closed then seen.len < required.len else inventory.next < inventory.groups.len {
    var header = arr 4 byte
    if inventory.next >= inventory.groups.len || !read p header then return false
    let expected = inventory.groups[inventory.next]
    let n = int (load u32 header 0)
    if n != int expected.size then return false
    var sealed = buffer byte
    for _ in 0..n { push sealed 0 }
    if !read p sealed then return false
    var signed = buffer byte
    if membership.box.open keeper floor journal.current.fs floor membership.box.Group sealed signed != std.vault.Ok then return false
    var event = buffer byte
    if membership.statement journal.current signed event != fs.Ok || !blobs.same event[32..64] floor then return false
    let id = try decode fs.Digest event[64..96]
    if !blobs.same id expected.id then return false
    let edit = try decode epoch_wire.Edit event[96..152]
    let member = epochs.Key { publication.token edit.stamp, id }
    if closed && !epochs.contains required member then return false
    for prior in seen { if blobs.same prior id then return false }
    push seen id
    let checked, stamp = std.vault.fsstamp keeper self.account.id self.writer self.recipient
    if checked != std.vault.Ok || !blobs.same stamp.revision self.stamp.revision || !blobs.same stamp.selection self.stamp.selection then return false
    let key = journal.groupkey journal.current.fs id
    var probe = arr 1 byte
    let size = recordread key 0 probe[0..0]
    if size == -66 then {
      if journal.write key sealed true != fs.Ok then return false
    } else {
      if size < 0 then return false
      var existing = buffer byte
      var clock = u64 0
      let valid = journal.recovery.retained keeper floor member existing clock
      if valid != fs.Ok || !blobs.same existing signed then return false
    }
    var saved = Saved { }
    if epoch_archive.receive event saved true != fs.Ok then return false
    inventory.next = inventory.next + 1
  }
  true
}
