-- Probe both services before opening a direct scene. With all three
-- grants, race the openers and use each connection before inspection.
fn main = {
  let opening = spawn coro std.clipboard.open ()
  let service = std.vault.open ()
  let client = try await opening
  if let port = service then {
    var v = port
    var c = try client
    if let _ = c.sceneout then { } else panic "missing scene writer"
    if let _ = c.scenein then { } else panic "missing scene reader"
    if let _ = std.clipboard.open () then panic "clipboard grant opened twice"
    assert std.clipboard.paste (ref c.clipboard) 1 0
    let reply = try recv c.clipboard.inbox
    assert (std.clipboard.header reply).op == std.clipboard.DONE
    let status, _ = std.vault.get v "missing"
    assert status == std.vault.Absent
    let _ = std.ui.window ()
    print "vault fixture connected to all three services\n"
    let _ = recv v.inbox
  } else {
    if let _ = client then panic "unexpected clipboard grant"
    let _ = std.ui.window ()
    print "vault fixture opened direct scene\n"
  }
}
