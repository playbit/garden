-- run: linked argument: ok
type Item = rec key int, next opt link Item
type Shelf = rec list buffer 3 Item, head opt link Item

fn inspect s Shelf = {
  assert s.list.len == 2
  assert s.list[1].key == 9
}
fn main = {
  var s = Shelf { buffer 3 Item, None }
  push s.list Item { 7, None }
  s.head = push s.list Item { 9, None }
  let child = try spawn cell inspect s
  assert try await child == 0
  let tx, rx = channel Shelf 1
  select { send tx s ok => assert ok }
  if let v = recv rx then if let h = v.head then assert h.key == 9 else panic "no head"
  print "linked argument: ok\n"
}
