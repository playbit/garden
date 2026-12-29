-- run: one 3, self two that is longer than fifteen bytes 4
-- run: a title longer than fifteen bytes 2 head 100 next 7
-- run: a title longer than fifteen bytes 2 head 31 next 30
-- A record can hold strings beside links to its own parts, or to nothing.
type Note = rec name str, next opt link Note, n int
type Item = rec key int, next opt link Item
type Shelf = rec title str, list buffer 3 Item, head opt link Item

fn show s ref Shelf = {
  let head = try s.head
  let next = try head.next
  print s.title " " s.list.len " head " head.key " next " next.key "\n"
}
fn make n int -> Shelf = {
  var s = Shelf { "a title longer than fifteen bytes", buffer 3 Item, None }
  push s.list Item { n, None }
  s.head = push s.list Item { n + 1, None }
  if let head = s.head then head.next = ref s.list[0]
  s
}
global kept Shelf = make 20

fn main = {
  let a = Note { "one", None, 3 }
  var b = Note { "two that is longer than fifteen bytes", None, 4 }
  b.next = Some (ref b)
  if a.next then panic "a link nobody made"
  let self = try b.next
  print a.name " " a.n ", self " self.name " " self.n "\n"
  var s = make 7
  s.list[1].key = 100
  show (ref s)
  kept = make 30
  show (ref kept)
}
