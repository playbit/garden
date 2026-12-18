-- run: single: ok
type Item = rec a int, b int
type Kind = enum#byte No#0 | Yes#7
type Envelope = rec tx opt wchan int, mode Kind
fn serve rx rchan Envelope = {
  let item = try recv rx
  assert item.mode == Yes
  try send (try item.tx) 42
}
type Request = rec result wchan int, file opt cap Memory, path str

fn receive inbox rchan Request = {
  for var request in inbox {
    if request.path.len == 0 then break
    if request.path[0] != 47 then break
    assert request.path.len == 5 && request.path[1] == 105
    if let file = request.file then {
      try send request.result (memsize file)
    } else try send request.result 0
  }
}

fn main = {
  let requests, input = channel Request
  let served = try spawn cell receive input
  let result, answer = channel int
  try send requests Request { clone result, memcreate 4096, "/item" }
  assert try recv answer == 4096
  try send requests Request { result, None, "/item" }
  assert try recv answer == 0
  drop requests
  assert try await served == 0
  if recv answer then panic "leaked writer"

  let wr, rd = channel Item 1
  select { send wr Item { 1, 2 } ok => assert ok; default => panic "not full" }
  select { send wr Item { 3, 4 } _ => panic "already full"; default => { } }
  assert (try recv rd).b == 2
  let out, inbox = channel Envelope 1
  let tx, rx = channel int
  select { send out Envelope { Some (clone tx), Yes } ok => assert ok; default => panic "not full" }
  select { send out Envelope { Some (clone tx), Yes } _ => panic "already full"; default => { } }
  let child = try spawn cell serve inbox
  drop tx
  assert (try recv rx) == 42
  assert try await child == 0
  if let _ = recv rx then panic "leaked clone"
  print "single: ok\n"
}
