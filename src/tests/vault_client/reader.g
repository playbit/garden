-- A marked boot is available even in a global initializer. An unmarked
-- Channel stays available to the program's own protocol.
fn marked -> bool = if let _ = std.start.envelope std.gateway.Boot then true else false

global initialgrant bool = marked ()

fn main = {
  if initialgrant then {
    assert !marked ()
    print "vault fixture took envelope before main\n"
    return
  }
  if let _ = std.vault.open () then panic "raw child received a vault grant"
  let _, inbox = endpoint int
  assert try recv inbox == 73
  print "vault fixture raw reader kept its channel\n"
}
