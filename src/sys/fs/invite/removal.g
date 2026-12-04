-- The founder keeps its writer grant. Remove every device of the named
-- account. Refuse if another continuing device would need a fresh wrap.
fn roster self membership.journal.Subject, index int, target arr 16 byte, first int, last int, out ref buffer byte -> bool = {
  if first < 2 || first > last || last == 9223372036854775807 || blobs.same target self.account.id then return false
  let prior = ref membership.journal.current.history[index]
  if !prior.complete || !blobs.same prior.openedfor self.id then return false
  let writer = membership.device prior self.id
  if writer < 0 || prior.devices.len < 2 then return false
  var entry = prior.devices[writer].entry
  if entry.role != membership.Writer || entry.scope != 1 then return false
  for member in prior.devices {
    if !blobs.same member.id self.id && !blobs.same member.entry.account target then return false
  }
  entry.first = first
  entry.last = last
  for i in 0..index + 1 {
    for member in membership.journal.current.history[i].devices {
      if membership.overlap entry member.entry then return false
    }
  }
  membership.append out "GRDNROS1"
  membership.append out (encode (u32 1))
  membership.append out (encode (u32 0))
  membership.append out (encode entry)
  true
}

-- A retry names the same predecessor, account and writer allocation. Return
-- the signed result of that decision without committing another epoch.
fn remove p ref Port, keeper ref std.vault.Link, target arr 16 byte, previous std.fs.Digest, first int, last int -> bool = {
  use membership.journal membership.box std.fs
  var self = journal.Subject { }
  if journal.grant keeper self 1 true != fs.Ok || !blobs.same journal.current.origin self.account.id then return false
  let index = membership.slot journal.current previous
  if index < 0 || index < journal.current.count - 2 then return false
  var plain = buffer byte
  if !roster self index target first last plain then return false
  var head = arr 32 byte
  if index == journal.current.count - 1 then {
    var directory = buffer std.vault.FsAccount
    push directory self.account
    if reader.transition keeper self plain directory head != fs.Ok then return false
  } else {
    let next = ref journal.current.history[index + 1]
    if !blobs.same (sha256 plain) next.record.roster then return false
    head = next.head
  }
  var signed = buffer byte
  if !keys.loadrecord (journal.policykey (u64 (index + 2)) false) journal.POLICY_MAX signed then return false
  var notice = buffer byte
  if box.seal keeper previous journal.current.fs previous box.Transition signed notice != std.vault.Ok then return false
  if journal.writerstamp self head 1 keeper != fs.Ok then return false
  reply p 0 (encode (u32 notice.len)) && history.sendbytes p notice
}

-- A prior member can authenticate the close with its old epoch key. The
-- notice contains the owner's signed successor and no new roster or wrap.
fn advance p ref Port, keeper ref std.vault.Link, owner arr 16 byte, previous std.fs.Digest -> bool = {
  use membership.journal membership.box std.vault std.fs
  if !journal.current.pinned || journal.current.forked || !blobs.same owner journal.current.origin then return false
  let index = membership.slot journal.current previous
  var self = journal.Subject { }
  if index < 0 || !journal.identify keeper self then return false
  for i in 0..index + 1 {
    if journal.current.history[i].complete && blobs.same journal.current.history[i].openedfor self.id then continue
    let head = journal.current.history[i].head
    if journal.cachedroster keeper self.recipient self.id head != fs.Ok then return false
  }
  if membership.device (ref journal.current.history[index]) self.id < 0 then return false
  var length = arr 4 byte
  if !read p length then return false
  let n = int (load u32 length 0)
  if n < journal.SIGNED + box.HEADER + 16 || n > journal.POLICY_MAX + box.HEADER + 16 then return false
  var encrypted = buffer byte
  for _ in 0..n { push encrypted 0 }
  if !read p encrypted then return false
  var signed = buffer byte
  if box.open keeper previous journal.current.fs previous box.Transition encrypted signed != vault.Ok then return false
  if signed.len < journal.SIGNED || load u64 signed 24 != u64 (index + 2) || !blobs.same signed[32..64] previous then return false
  let checked, stamp = vault.fsstamp keeper self.account.id self.writer self.recipient
  if checked != vault.Ok || !blobs.same self.stamp.revision stamp.revision || !blobs.same self.stamp.selection stamp.selection then return false
  if journal.acceptpolicy signed[0..journal.SIGNED] signed[journal.SIGNED..signed.len] false != fs.Ok then return false
  reply p 0 (sha256 signed[0..membership.RECORD])
}

fn handle s ref Service, keeper ref std.vault.Link -> bool = {
  let cmd = s.command
  let id = std.base58.encode s.id
  let removing = cmd.len > 7 && blobs.same cmd[0..7] "remove."
  let start = if removing then 7 else 8
  let sep = start + id.len
  if cmd.len <= sep + 1 || !removing && !blobs.same cmd[0..8] "advance." || !blobs.same cmd[start..sep] id || cmd[sep] != 46 then return false
  var action = arr 8 byte
  var previous = arr 32 byte
  if !read (ref s.port) action || !blobs.same action (if removing then "GRDNREM1" else "GRDNADV1") || !read (ref s.port) previous then return false
  if !blobs.same cmd[sep + 1..cmd.len] (std.base58.encode previous) then return false
  if removing then remove (ref s.port) keeper s.id previous s.boot.mount.first s.boot.mount.last else advance (ref s.port) keeper s.id previous
}

fn main = {
  var s = try bootservice ()
  var ok = false
  if let opened = custody s then {
    var keeper = opened
    ok = handle s keeper
  }
  finish s ok
}
