-- run: records 68 4 71
-- Test both tuple halves. A failed map or mount also takes the Space.
fn main = {
  let key = sha256 "fixture"
  let text = "Grow"
  let prior = recordretry 1
  assert recordretry prior == 1
  assert recordstage 68 == 0
  assert recordwrite 64 text == 0
  let size, digest = recordhash "" 64 4
  let check = sha256 text
  assert size == 68
  for i in 0..32 { assert digest[i] == check[i] }
  assert recordfinish key > 0
  var state = arr 40 byte
  assert recordhashstep (-1) key 64 4 state == 4
  for i in 0..32 { assert state[i] == check[i] }
  var buf = arr 4 byte
  assert recordread key 64 buf == 68 && buf[3] == 119
  let _, refused = recordgrant key
  assert recordmount (try refused) < 0
  let _, invalid = recordgrant key
  let error, emptybytes = recordmap (try invalid) 0
  assert error < 0 && emptybytes.len == 0
  let n, valid = recordgrant key
  let code, bytes = recordmap (try valid) n
  assert code == 0 && bytes.len == 4 && bytes[1] == 114
  let other = sha256 "discard"
  assert recordedit 1 64 text == 0
  assert recordeditread 1 64 buf == 0 && buf[0] == 71
  assert recordadopt 1 68 == 0
  assert recordpublish other > 0
  assert recorddrop other >= 0
  let missing, nothing = recordgrant other
  assert missing < 0
  if let _ = nothing then panic "unexpected grant"
  print "records " n " " bytes.len " " bytes[0] "\n"
}
