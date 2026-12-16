-- expect: ok
-- The public byte mailbox binding must resolve in a standalone source file.
fn main writer wchan arr byte = {
  var control = writer
  let status, port = std.mailbox.offer control "header"
  if let handle = port then {
    var local = handle
    assert status == 0 && std.mailbox.write local "data" None
  }
}
