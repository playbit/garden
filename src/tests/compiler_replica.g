-- run: replica: 1 3
fn main = {
  use std.replica
  var limits = arr 24 byte
  assert replica.limits "" < 0
  assert replica.limits limits == 0
  var id = arr 16 byte
  let name = "0123456789abcdef"
  assert replica.open name id true == 0
  assert replica.write "key" "abc" >= 0
  var text = arr 8 byte
  assert replica.read "key" text == 3
  assert text[0] == 97 && text[1] == 98 && text[2] == 99
  let count, size = replica.usage "k"
  assert replica.flush () >= 0
  var hash = arr 32 byte
  let tree, revision = replica.root "bad" hash
  assert tree < 0 && revision == 0
  var tx, _ = channel arr byte
  assert replica.publish tx 0 name < 0
  assert replica.retire "bad" < 0
  print "replica: " count " " size "\n"
}
