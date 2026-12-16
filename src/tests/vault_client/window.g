fn main startup std.start.Grants = {
  var grants = startup
  let client = std.clipboard.open (ref grants)
  let service = std.vault.open (ref grants)
  if let port = service then {
    var v = port
    var c = try client
    if let _ = c.sceneout then { } else panic "missing scene writer"
    if let _ = c.scenein then { } else panic "missing scene reader"
    if let _ = std.clipboard.open (ref grants) then panic "clipboard grant opened twice"
    assert std.clipboard.paste (ref c.clipboard) 1 0
    let reply = try recv c.clipboard.inbox
    assert (std.clipboard.header reply).op == std.clipboard.DONE
    let status, _ = std.vault.get v "missing"
    assert status == std.vault.Absent
    let _ = std.ui.window (ref grants)
    print "vault fixture connected to all three services\n"
    let _ = recv v.inbox
  } else {
    if let _ = client then panic "unexpected clipboard grant"
    let _ = std.ui.window (ref grants)
    print "vault fixture opened direct scene\n"
  }
}
