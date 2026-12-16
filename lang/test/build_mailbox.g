-- expect: ok
-- The public byte mailbox binding must resolve in a standalone source file.
fn main writer wchan arr byte = {
  var control = writer
  let status, port = std.mailbox.offer control "header"
  if let handle = port then {
    let data, _ = std.mailbox.split arr byte handle
    assert status == 0 && send data (copy "data")
  }
}
