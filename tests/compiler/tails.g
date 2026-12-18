-- run: tails 3 100 3 9 4 9
type Packet = rec id u16, body arr byte
type Queue = rec n int, entries buffer u32

fn packet text str -> Packet = Packet { 3, copy text }
fn append q Queue -> Queue = {
  var copyq = q
  push copyq.entries 4
  copyq
}
fn main = {
  var p = packet "abcd"
  let src = "garden"
  p.body = copy src[0..6]
  assert p.body.len == 6 && p.body[5] == 110
  var q = Queue { 3, buffer u32 }
  push q.entries 9
  let next = append q
  assert q.entries.len == 1 && next.entries.len == 2
  print "tails " p.id " " p.body[3] " " q.n " " q.entries[0] " " next.entries[1] " " next.entries[0] "\n"
  exit 0
}
