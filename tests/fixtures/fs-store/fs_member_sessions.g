-- Reboot the membership store into the production filesystem session loop.
fn main incoming rchan fs_mount_member.Setup = {
  use sys.fs
  var setup = try recv incoming
  assert setup.phase == 4
  fs_mount_member.restore ()
  assert fs.membership.journal.current.count == 4
  fs_reader_rotation.reopen (ref setup.keeper)
  if let requests = setup.root then {
    let _, assets = channel std.fs.Attach 1
    let tx, _ = channel arr byte 1
    let _, rx = channel arr byte 1
    var m = fs.Mount { root = clone requests, notices = setup.notices, source = Some assets, websend = Some tx, webrecv = Some rx }
    fs.sessions m std.fs.Ok
  }
}
