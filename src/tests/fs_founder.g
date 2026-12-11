fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  let ready, grant = fs.session root
  if ready == fs.Denied then {
    print "founder: session denied\n"
    return
  }
  assert ready == fs.Ok
  var s = try grant
  let name = "owner's first note"
  let body = "Retained bytes from the owner's private filesystem."
  let receipt = fs.recover s (fs_client.id 1)
  if receipt.status == fs.Missing then {
    let info = fs_client.save s name body 1
    assert info.file == 1000
    print "founder: encrypted note saved\n"
  } else {
    assert receipt.status == fs.Ok && receipt.info.file == 1000
    fs_client.body s name body
    let status, _ = fs.pin root receipt.info.blob
    assert status == fs.Denied
    print "founder: private note reopened offline\n"
  }
}
