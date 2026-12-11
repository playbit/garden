-- Pin a LIST/NEXT result while its birth is admitted, then sign a successor
-- that retains the other two births. The device keeps both epoch wraps.
fn pinned -> std.fs.Token = {
  use sys.fs
  var iterator = fs.Handle { mode = std.fs.LIST, generation = fs.history.len, cursor = fs.tree.nodes[0].child }
  loop {
    let row = fs.nextentry 1 0 0 iterator
    assert row.status == std.fs.Ok
    if row.info.file == 1002 then return row.file
    assert fs.release (fs.slot 1 row.file) == std.fs.Ok
  }
}

fn keep keeper ref std.vault.Link, who sys.fs.membership.journal.Subject, a sys.fs.epochs.Key, b sys.fs.epochs.Key = {
  use sys.fs sys.fs.membership sys.fs.membership.journal std.vault
  let old = journal.current.history[0]
  var device = old.devices[0].entry
  device.role = membership.Reader
  device.first = 0
  device.last = 0
  var roster = buffer byte
  membership.append roster "GRDNROS1"
  membership.append roster (encode (u32 1))
  membership.append roster (encode (u32 0))
  membership.append roster (encode device)
  var close = buffer byte
  if fs.resolver.names.compare (encode a.publication) (encode b.publication) < 0 then {
    membership.append close (encode a)
    membership.append close (encode b)
  } else {
    membership.append close (encode b)
    membership.append close (encode a)
  }
  assert vault.fsgenerate keeper "successor" vault.EpochKey == vault.Ok
  let got, commitment = vault.fspublic keeper "successor" vault.EpochKey
  assert got == vault.Ok
  var p = old.record
  p.previous = old.head
  p.number = 2
  p.close = sha256 close
  p.roster = sha256 roster
  p.commitment = try decode std.fs.Digest commitment
  let head = sha256 (encode p)
  let signer = journal.keyname fs.filesystem who.account.id vault.OwnerKey
  var signed = buffer byte
  assert membership.signedpolicy p keeper signer signed == vault.Ok
  assert journal.acceptpolicy signed close false == std.fs.Ok
  var ctx = std.fs_wrap.Context { fs.filesystem, head, who.id, std.fs_wrap.EPOCH_SECRET }
  let sealed, wrap = vault.fsenvelope keeper "successor" device.recipient ctx
  assert sealed == vault.Ok
  var encrypted = buffer byte
  assert membership.box.seal keeper "successor" fs.filesystem head membership.box.Roster roster encrypted == vault.Ok
  var anchors = buffer vault.FsAccount
  push anchors who.account
  assert journal.retainroster keeper head wrap encrypted anchors == std.fs.Ok
}
