-- expect: ok
-- run: received: head 3
-- run: main:10 send: a link in the value lands on no value of its type
-- run: (a fault record)
-- A value that leaves the cell with a link the program left on what is
-- no value now is refused where it leaves, since its reader's check would
-- drop it and the sender would never hear (lang.md 3, "Messages are
-- flat"): a shelf whose head links its third item is sent and received,
-- then emptied with the head left there, and the second send ends the
-- cell. The same check stands before a spawn's argument, an encode, a
-- store and a select's send case, which the program reaches only on a
-- length it never has.
type Item = rec key int, next opt link Item;
type Shelf = rec list buffer 3 Item, head opt link Item;
fn shelve s Shelf = { print "shelved " s.list.len "\n"; };
fn main = {
  let w, r = channel Shelf 1;
  var s = Shelf { buffer 3 Item, None };
  push s.list Item { 1, None };
  push s.list Item { 2, None };
  s.head = push s.list Item { 3, None };
  if s.list.len == 7 then {
    let c = try spawn shelve s;
    let e = encode s;
    let m = try memcreate 4096;
    let bytes = try map m;
    store bytes 0 s;
    print e.len "\n";
    select { send w s => print "selected\n"; };
  };
  try send w s;
  if let t = recv r then if let h = t.head then print "received: head " h.key "\n";
  s.list = buffer 3 Item;
  try send w s;
  print "not reached\n";
};
