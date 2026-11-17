-- expect: same
-- Persistent roots of fixed-size types (lang.md 3, "Persistent roots"):
-- entries of the instance's table, read before main and read and written
-- as plain memory, written back by commit, one root or several in one
-- transaction. A fixed-size type with a zero value persists: a number, a
-- rec, an enum, an opt, an arr and a buffer with a count, and links between the parts of
-- one root, which the read of its entry checks as decode checks bytes.
type Mode = enum Idle | Run speed float | Done;
type Node = rec key int, next opt int;
type Ring = rec nodes arr 4 Node, head int;
type Settings = rec size float, name buffer 16 byte, mode Mode;
type Item = rec key int, next opt link Item;
type Chain = rec items arr 3 Item, head opt link Item;
persist count int;
persist settings Settings;
persist ring Ring;
persist marks arr 8 byte;
persist chain Chain;
fn main = {
  if let h = chain.head then { if let n = h.next then print "chain " h.key " " n.key "\n"; };
  count = count + 1;
  settings.size = 2.5;
  settings.mode = Run { 1.5 };
  marks[0] = 7;
  ring.nodes[1].key = count;
  ring.head = 1;
  chain.items[0].key = count;
  chain.items[2].key = count * 10;
  chain.items[0].next = ref chain.items[2];
  chain.head = ref chain.items[0];
  commit count;
  commit settings ring marks chain;
  print "count " count "\n";
  exit 0;
};
