-- expect: ok
-- run: ring: 3 1 4
-- run: into an item: none
-- run: misaligned: none
-- run: past the end: none
-- run: a bare link of 0: none
-- run: into the variant the tag names: none
-- run: in a buffer: 9
-- run: past a buffer's length: none
-- run: the element live, its link out of range: none
-- run: the element live: 10
-- run: the value itself: 5
-- run: a type the value does not hold: none
-- Links in decoded bytes (lang.md 3, "Messages are flat"): a link passes
-- the check decode makes when it lands where the value's layout has a value
-- of the link's type that the check reads as one. Bytes are written into a
-- mapped object as C lays the value out, as a peer in another cell would
-- write them. A ring of four items, each linked to the next, its head to
-- the third and two bare links to the first and the last, decodes and its
-- links read back; the same bytes with the head moved into the middle of an
-- item, to a misaligned byte or past the end, or with a bare link of 0, are
-- None. A shelf's link lands in an element of a buffer below its length,
-- and not in the item of a variant, even one the tag names, whose bytes
-- are another variant's once the tag changes, nor in an element past the
-- length, which the check did not read: once the length takes the element
-- in, its own link is checked, and then the link lands. A node's
-- link lands on the node itself, and one to a type the node does not hold
-- lands nowhere.
type Item = rec key int, next opt link Item;
type Ring = rec items arr 4 Item, head opt link Item, to arr 2 link Item;
type Slot = enum Empty | Full item Item;
type Shelf = rec slots arr 2 Slot, list buffer 3 Item, pick opt link Item;
type Node = rec key int, up opt link Node, far opt link Item;
fn ring what view byte, b view byte = {
  if let r = decode Ring b[0..80] then {
    if let h = r.head then print what ": " h.key " " r.to[0].key " " r.to[1].key "\n";
  } else print what ": none\n";
};
fn shelf what view byte, b view byte = {
  if let s = decode Shelf b[0..112] then {
    if let p = s.pick then print what ": " p.key "\n";
  } else print what ": none\n";
};
fn node what view byte, b view byte = {
  if let x = decode Node b[0..16] then {
    if let u = x.up then print what ": " u.key "\n";
  } else print what ": none\n";
};
fn main = {
  let m = try memcreate 4096;
  let b = try map m;
  for i in 0..4 { store b (16 * i) (i + 1); store b (16 * i + 8) (i32 (if i < 3 then 8 else 0)); };
  store b 64 (i32 (32 - 64));
  store b 68 (i32 (0 - 68));
  store b 72 (i32 (48 - 72));
  ring "ring" b;
  store b 64 (i32 (24 - 64));
  ring "into an item" b;
  store b 64 (i32 (17 - 64));
  ring "misaligned" b;
  store b 64 (i32 100);
  ring "past the end" b;
  store b 64 (i32 (32 - 64));
  store b 72 (i32 0);
  ring "a bare link of 0" b;
  let s = b[1024..2048];
  store s 0 (byte 1);
  store s 8 7;
  store s 16 (i32 0);
  store s 48 1;
  store s 56 9;
  store s 64 (i32 0);
  store s 72 10;
  store s 80 (i32 1073741824);
  store s 104 (i32 (8 - 104));
  shelf "into the variant the tag names" s;
  store s 104 (i32 (56 - 104));
  shelf "in a buffer" s;
  store s 104 (i32 (72 - 104));
  shelf "past a buffer's length" s;
  store s 48 2;
  shelf "the element live, its link out of range" s;
  store s 80 (i32 0);
  shelf "the element live" s;
  let n = b[2048..2064];
  store n 0 5;
  store n 8 (i32 (0 - 8));
  store n 12 (i32 0);
  node "the value itself" n;
  store n 12 (i32 (0 - 12));
  node "a type the value does not hold" n;
  exit 0;
};
