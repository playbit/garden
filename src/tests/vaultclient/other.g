fn clipboard -> int = {
  if let _ = std.clipboard.open () then print "vault fixture also has clipboard\n"
  0
}

-- A receive-only channel can carry an ordinary program protocol. The
-- child checks for a vault grant and exits without taking this message.
fn main = {
  let opened = go clipboard ()
  exercise 2
  let _ = await opened
  if !std.start.hasgrants () then {
    let tx, rx = channel std.gateway.Boot
    let _ = try spawn (prog first.main) "reader" rx
    assert !send tx std.gateway.Boot { }
    print "vault fixture raw reader kept its channel\n"
  }
}
