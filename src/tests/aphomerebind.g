-- A restarted Home can start at generation one again. The AP keeps its
-- account worker and reads the vault before reporting status to the new Home.
fn emptyvault input rchan arr byte, output wchan arr byte -> int = {
  for bytes in input {
    let request = try decode std.vault.Request bytes
    if !send output (encode std.vault.Reply { serial = request.serial, status = std.vault.Absent }) then return 0
  }
  0
}

fn attempt tx wchan arr byte, rx rchan arr byte = {
  try send tx (std.account.packet std.account.BEGIN 1 "\0x")
  let reply = try recv rx
  assert reply.len == 9 && reply[0] == std.account.REFUSED && std.account.serial reply == 1
}

fn main = {
  let write, requests = channel arr byte
  let replies, read = channel arr byte
  let _ = go emptyvault requests replies
  let replace, bindings = channel sys.ap.Boot
  let notify, updates = channel arr byte
  let transport, _ = channel std.quic.Request
  let commands, input = channel arr byte
  let output, responses = channel arr byte
  let wake, _ = channel arr byte 1
  let _ = go sys.ap.homes bindings updates std.quic.Service { transport } (std.vault.link write read) input output wake
  try send notify (copy "")
  assert (try recv responses)[0] == std.account.STATUS
  attempt commands responses
  for _ in 0..3 {
    let tx, rx = channel arr byte
    let out, inbox = channel arr byte
    try send replace sys.ap.Boot { tohome = Some out, home = Some rx }
    let status = try recv inbox
    assert status.len == 9 && status[0] == std.account.STATUS
    attempt tx inbox
  }
  print "Home rebound three times and each replacement started a fresh sign-in generation\n"
}
