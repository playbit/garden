-- expect: same
-- Persistent roots of fixed-size types (lang.md 3, "Persistent roots"):
-- entries of the instance's table, read before main and read and written
-- as plain memory, written back by commit, one root or several in one
-- transaction. A fixed-size type with a zero value and no link persists:
-- a number, a rec, an enum, an opt, a fix, a bound.
type Mode = enum Idle | Run speed float | Done;
type Node = rec key int, next opt int;
type Ring = rec nodes fix 4 Node, head int;
type Settings = rec size float, name bound 16 byte, mode Mode;
persist count int;
persist settings Settings;
persist ring Ring;
persist marks fix 8 byte;
fn main = {
  count = count + 1;
  settings.size = 2.5;
  settings.mode = Run { 1.5 };
  marks[0] = 7;
  ring.nodes[1].key = count;
  ring.head = 1;
  commit count;
  commit settings ring marks;
  print "count " count "\n";
  exit 0;
};
