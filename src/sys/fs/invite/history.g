-- Descriptors in the signed close are ordered by publication ID. Send their
-- encrypted groups in dependency order so the reader can admit one at a time.
const LIMIT int = keys.MAX + epochwire.STATEMENTS * (4 + membership.box.WIRE_MAX)

type Item = rec key std.fs.Digest, clock u64, size int

fn plan items ref buffer epochwire.STATEMENTS Item -> int = {
  use membership.journal
  var total = 0
  for epoch in 1..journal.current.count {
    let floor = journal.current.history[epoch - 1].head
    let start = items.len
    for member in journal.current.history[epoch].closed {
      var found = false
      for saved in epocharchive.saves {
        if !blobs.same floor saved.epoch || !epochs.same saved.key member then continue
        let key = journal.groupkey journal.current.fs member.digest
        var probe = arr 1 byte
        let size = recordread key 0 probe[0..0]
        if size < membership.box.HEADER + 17 || size > membership.box.WIRE_MAX then return -1
        let item = Item { key, saved.edit.stamp.clock, size }
        if items.len == epochwire.STATEMENTS then return -1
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
    if !keys.loadrecord item.key item.size sealed || sealed.len != item.size then return false
    if journal.writerstamp self head 1 keeper != std.fs.Ok then return false
    if !sendbytes p (encode (u32 item.size)) || !sendbytes p sealed then return false
  }
  true
}

fn receive p ref Port, keeper ref std.vault.Link, self membership.journal.Subject, length int -> bool = {
  use membership.journal std.fs std.vault
  var remaining = length
  for epoch in 1..journal.current.count {
    let floor = journal.current.history[epoch - 1].head
    var closed = buffer epochwire.STATEMENTS epochs.Key
    for member in journal.current.history[epoch].closed { push closed member }
    var seen = arr epochwire.STATEMENTS bool
    for _ in 0..closed.len {
      use membership.box
      var header = arr 4 byte
      if remaining < 4 || !read p header then return false
      let n = int (load u32 header 0)
      if n < box.HEADER + 17 || n > box.WIRE_MAX || n > remaining - 4 then return false
      remaining = remaining - 4 - n
      var sealed = buffer byte
      for _ in 0..n { push sealed 0 }
      if !read p sealed then return false
      var signed = buffer byte
      if box.open keeper floor journal.current.fs floor box.Group sealed signed != vault.Ok then return false
      var event = buffer byte
      if membership.statement journal.current signed event != fs.Ok || !blobs.same event[32..64] floor then return false
      let id = try decode fs.Digest event[64..96]
      var index = -1
      for i in 0..closed.len { if blobs.same closed[i].digest id then index = i }
      if index < 0 || seen[index] then return false
      seen[index] = true
      let checked, stamp = vault.fsstamp keeper self.account.id self.writer self.recipient
      if checked != vault.Ok || !blobs.same stamp.revision self.stamp.revision || !blobs.same stamp.selection self.stamp.selection then return false
      let key = journal.groupkey journal.current.fs id
      var probe = arr 1 byte
      let size = recordread key 0 probe[0..0]
      if size == -66 then {
        if journal.write key sealed true != fs.Ok then return false
      } else {
        if size < 0 then return false
        var existing = buffer byte
        var clock = u64 0
        let valid = journal.recovery.retained keeper floor closed[index] existing clock
        if valid != fs.Ok || !blobs.same existing signed then return false
      }
      var saved = Saved { }
      if epocharchive.receive event saved true != fs.Ok then return false
    }
  }
  if remaining != 0 then return false
  let checked, stamp = vault.fsstamp keeper self.account.id self.writer self.recipient
  if checked != vault.Ok || !blobs.same stamp.revision self.stamp.revision || !blobs.same stamp.selection self.stamp.selection then return false
  if let grant = membership.access journal.current self.id then return journal.mountedgrant self grant.scope false == fs.Ok
  false
}
