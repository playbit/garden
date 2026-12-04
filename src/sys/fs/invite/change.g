-- Each membership change preserves surviving roles and scopes. The founder
-- selects its new range; other writers get contiguous ranges in device order.
type Replacement = rec retired std.fs.Digest, entry membership.Enrollment

-- A recovered disk must never license retired keys or a duplicate writer.
fn roster founder std.fs.Digest, index int, target arr 16 byte, next opt Replacement, first int, last int, out ref buffer byte -> bool = {
  use membership.journal
  if index < 0 || index >= journal.current.count || first < 2 || first > last || last == 9223372036854775807 || blobs.same target journal.current.origin then return false
  let prior = ref journal.current.history[index]
  if !prior.complete then return false
  let writer = membership.device prior founder
  if writer < 0 || !blobs.same prior.devices[writer].entry.account journal.current.origin || prior.devices[writer].entry.role != membership.Writer || prior.devices[writer].entry.scope != 1 then return false
  var kept = buffer membership.Device
  if let replacement = next then {
    let old = membership.device prior replacement.retired
    if old < 0 || !blobs.same prior.devices[old].entry.account target || !blobs.same replacement.entry.account target then return false
    let id = membership.credential journal.current.fs target replacement.entry.writer replacement.entry.recipient
    for i in 0..index + 1 {
      for known in journal.current.history[i].devices {
        if blobs.same known.entry.writer replacement.entry.writer || blobs.same known.entry.recipient replacement.entry.recipient then return false
      }
    }
    var entry = replacement.entry
    entry.role = prior.devices[old].entry.role
    entry.scope = prior.devices[old].entry.scope
    entry.first = 0
    entry.last = 0
    let fresh = membership.Device { id, entry, prior.devices[old].verifier }
    var inserted = false
    for member in prior.devices {
      if blobs.same member.id replacement.retired then continue
      if !inserted && resolver.names.compare id member.id < 0 then {
        push kept fresh
        inserted = true
      }
      push kept member
    }
    if !inserted then push kept fresh
  } else {
    for member in prior.devices { if !blobs.same member.entry.account target then push kept member }
    if kept.len == prior.devices.len then return false
  }
  membership.append out "GRDNROS1"
  membership.append out (encode (u32 kept.len))
  membership.append out (encode (u32 0))
  let width = last - first + 1
  var high = last
  for member in kept {
    var entry = member.entry
    if entry.role == membership.Writer then {
      if blobs.same member.id founder then {
        entry.first = first
        entry.last = last
      } else {
        if high >= 9223372036854775807 - width then return false
        entry.first = high + 1
        high = high + width
        entry.last = high
      }
      for i in 0..index + 1 {
        for older in journal.current.history[i].devices {
          if membership.overlap entry older.entry then return false
        }
      }
    }
    membership.append out (encode entry)
  }
  true
}

fn add accounts ref buffer std.vault.FsAccount, signer std.vault.FsAccount = {
  for a in accounts { if evidence.same a signer then return }
  push accounts signer
}

fn directory prior ref membership.Policy, target arr 16 byte, retired opt std.fs.Digest, out ref buffer std.vault.FsAccount = {
  for member in prior.devices {
    if let id = retired then {
      if blobs.same member.id id then continue
    } else if blobs.same member.entry.account target then continue
    add out std.vault.FsAccount { member.entry.account, member.verifier }
  }
}
