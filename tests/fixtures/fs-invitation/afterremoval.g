-- The continuing writer can read retained content and write under the new epoch.
fn save name str, body str, serial u64, first int = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  let ready, grant = fs.session root
  assert ready == fs.Ok
  var s = try grant
  fsclient.body s "owner's first note" "Retained bytes from the owner's private filesystem."
  let receipt = fs.recover s (fsclient.id serial)
  if receipt.status == fs.Missing then {
    let info = fsclient.save s name body serial
    assert info.file == first
  } else {
    assert receipt.status == fs.Ok && receipt.info.file == first
  }
  fsclient.body s name body
  print "founder: new epoch note ready\n"
}

fn main = save "after reader removal" "Only the remaining member has this epoch key." 2 3000

fn shared = save "before replacement" "Saved while the original reader was enrolled." 3 2000

fn replaced = save "after device replacement" "Only the remaining member has this epoch key." 4 4000

fn history = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fsclient.connected root
  assert (fsclient.save s "history a" "First saved entry" 11).file == 1016
  assert (fsclient.save s "history b" "Second saved entry" 12).file == 1017
  assert (fsclient.save s "history c" "Third saved entry" 13).file == 1018
  print "founder: four separate publications ready\n"
}
