-- Source attaches before an account is selected. Its first private grant can
-- become usable on that channel; a retired selection must acquire a fresh one.
fn grantinfo session ref std.fs.Session -> std.fs.Status = {
  let reply = std.fs.call session std.fs.Request { op = std.fs.GRANT_INFO }
  reply.status
}

fn sourcesession assets std.fs.Root, ready wchan bool, resume rchan bool -> int = {
  use std.fs
  var root = assets
  assert try recv resume
  let first, offered = fs.session root
  assert first == fs.Ok
  var source = try offered
  assert grantinfo source == fs.Denied
  try send ready true
  assert try recv resume
  assert grantinfo source == fs.Ok
  try send ready true
  assert try recv resume
  assert grantinfo source == fs.Stale
  if let rx = source.rx then {
    if let _ = recv rx then panic "retired Source session returned a reply"
  } else panic "missing Source session reply channel"
  try send ready true
  assert try recv resume
  let next, offeredagain = fs.session root
  assert next == fs.Ok
  var renewed = try offeredagain
  assert grantinfo renewed == fs.Ok
  try send ready true
  0
}

-- Reboot the membership store into the production filesystem session loop.
fn main = {
  use sys.fs
  let _, incoming = endpoint fsmountmember.Setup
  var setup = try recv incoming
  assert setup.phase == 4 || setup.phase == 5
  fsmountmember.restore ()
  assert fs.membership.journal.current.count == 4
  if setup.phase == 4 then fsreaderrotation.reopen (ref setup.keeper)
  if let requests = setup.root then {
    if setup.phase == 4 then {
      let _, assets = channel std.fs.Attach 1
      let tx, _ = channel arr byte 1
      let _, rx = channel arr byte 1
      var m = fs.Mount { root = clone requests, notices = setup.notices, source = Some assets, websend = Some tx, webrecv = Some rx }
      fs.sessions m std.fs.Ok
      return
    }
    let out, assets = channel std.fs.Attach 1
    let worker = spawn coro sourcesession std.fs.Root { out } (clone setup.ready) (clone setup.resume)
    var m = fs.Mount { root = requests, notices = setup.notices, source = Some assets }
    fs.sessions m std.fs.Ok
    let _ = await worker
  }
}
