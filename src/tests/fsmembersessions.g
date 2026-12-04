-- Reboot the membership store into the production filesystem session loop.
fn main = {
  let _, incoming = endpoint fsmountmember.Setup
  var setup = try recv incoming
  assert setup.phase == 3
  fsmountmember.restore ()
  assert sys.fs.membership.journal.current.count == 3
  if let requests = setup.root then {
    var m = sys.fs.Mount { root = requests, notices = setup.notices }
    sys.fs.sessions m std.fs.Ok
  }
}
