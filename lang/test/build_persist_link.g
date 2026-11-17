-- expect: ok
-- run: committed
-- run: persist shelf: a link in it lands on no value of its type: nothing committed
-- run: (a fault record; on the next start:)
-- run: head 3
-- run: committed
-- run: persist shelf: a link in it lands on no value of its type: nothing committed
-- A link in a persistent root that the program leaves on what is no value
-- now, an element past a buffer's length, would make the root's entry one
-- its read refuses (lang.md 3, "What may persist"), so commit refuses it:
-- the shelf is committed with its head on the third item, then emptied
-- with the head left there, and the second commit ends the cell before
-- anything of it is written. The next start reads the first.
type Item = rec key int, next opt link Item;
type Shelf = rec list buffer 3 Item, head opt link Item;
persist shelf Shelf;
fn main = {
  if let h = shelf.head then print "head " h.key "\n";
  shelf.list = buffer 3 Item;
  push shelf.list Item { 1, None };
  push shelf.list Item { 2, None };
  shelf.head = push shelf.list Item { 3, None };
  commit shelf;
  print "committed\n";
  shelf.list = buffer 3 Item;
  commit shelf;
  exit 0;
};
