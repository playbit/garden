-- The continuing writer can read retained content and write under the new epoch.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  let ready, grant = fs.session root
  assert ready == fs.Ok
  var s = try grant
  fsclient.body s "owner's first note" "Retained bytes from the owner's private filesystem."
  let name = "after reader removal"
  let body = "Only the remaining member has this epoch key."
  let receipt = fs.recover s (fsclient.id 2)
  if receipt.status == fs.Missing then {
    let info = fsclient.save s name body 2
    assert info.file == 3000
  } else {
    assert receipt.status == fs.Ok && receipt.info.file == 3000
  }
  fsclient.body s name body
  print "founder: new epoch note ready\n"
}
