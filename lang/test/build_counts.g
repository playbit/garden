-- expect: ok
-- run: shelf 3 0 3 1
-- run: channels 2 3 3
-- run: empty 0 0 3 0
-- run: decoded 3 9
-- run: names 4 2 1
-- The count after arr and buffer (lang.md 2, "Types"; docs/lang_plan.md
-- A11), a literal or a constant before the element type. In a type a name
-- with a type after it is the count, since no type is followed by
-- another; where a type is written as an expression a name is the count
-- when it resolves to a constant and the element type when it does not,
-- so "channel arr Item DEPTH" is a channel of arr Item of depth DEPTH and
-- "channel arr N Item DEPTH" one of arr N Item. A type word is no
-- reserved name: a field, a local and a parameter called buffer or arr.
const N int = 3;
const DEPTH int = 2;
type Item = rec id int;
type Shelf = rec items arr N Item, log buffer N Item, rest buffer Item;
type Holder = rec buffer buffer N byte, arr arr 2 int;
fn sized w wchan arr Item = drop w;
fn counted w wchan arr N Item = drop w;
fn twice buffer int, arr int -> int = buffer * arr;
fn main = {
  var s = Shelf { };
  s.items[2] = Item { 3 };
  push s.log Item { 1 };
  print "shelf " s.items[2].id " " s.rest.len " " s.items.len " " s.log.len "\n";
  let atx, arx = channel arr Item DEPTH;
  let ctx, crx = channel arr N Item DEPTH;
  let utx, urx = channel arr N Item;
  try send ctx s.items;
  let got = try recv crx;
  print "channels " DEPTH " " got[2].id " " N "\n";
  sized atx;
  counted utx;
  drop arx;
  drop ctx;
  drop urx;
  var b = buffer N Item;
  var g = buffer Item;
  var a = arr N Item;
  print "empty " b.len " " g.len " " a.len " " a[0].id "\n";
  let buffer = encode s.items;
  if let back = decode arr N Item buffer then print "decoded " back.len " " (back[2].id * N) "\n";
  var h = Holder { };
  push h.buffer 7;
  h.arr[1] = 2;
  let arr = h.arr[1];
  print "names " (twice arr arr) " " arr " " h.buffer.len "\n";
  exit 0;
};
