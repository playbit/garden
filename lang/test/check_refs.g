-- expect: ok
-- build: E027 main:1 Growable vec Node (A5)
-- build: E027 main:2 Growable vec Node (A5)
-- build: E027 main:3 Growable vec Node (A5)
-- build: E027 main:4 Growable vec Node (A5)
-- build: E027 main:5 Growable vec Item (A5)
-- build: E027 main:6 Growable push (A5)
-- build: E027 main:7 Growable vec Item (A5)
-- build: E027 main:9 Growable vec Item (A5)
-- build: E027 main:15 Growable vec Node (A5)
-- build: E027 main:15 Growable link Node (A5)
-- build: E027 main:17 Growable vec Item (A5)
-- build: E027 main:18 Growable vec Node (A5)
-- build: E027 insert:0 Growable vec Node (A5)
-- build: E027 insert:1 Growable vec Node (A5)
-- build: E027 insert:1 Growable push (A5)
-- build: E027 insert:2 Growable vec Node (A5)
-- build: E027 insert:3 Growable push (A5)
-- Binding and references (lang.md 2): what let and var copy, when a var of
-- reference type retargets and when it writes through, ref place, copy r,
-- the implicit ref at a ref T parameter, link fields read as references.
type Node = rec key int, left opt link Node, right opt link Node;
type Item = rec id int, w float;
fn insert pool ref vec Node, key int = {
  if pool.len == 0 then { push pool Node { key, None, None }; return; };
  var cur = ref pool[0];
  loop {
    if key == cur.key then return;
    let next = if key < cur.key then cur.left else cur.right;
    if next then { cur = next; continue; };
    let leaf = push pool Node { key, None, None };
    if key < cur.key then cur.left = leaf else cur.right = leaf;
    return;
  };
};
fn count pool view Node -> int = { var n = 0; for node in pool { n = n + 1; }; n; };
fn main = {
  var pool = vec Node;
  insert pool 5;
  insert pool 3;
  insert pool 8;
  var items = vec Item;
  push items Item { 1, 0 };
  let first = ref items[0];
  first.w = 2;
  var r = ref items[0];
  r = first;
  r = Item { 2, 1 };
  let x = copy r;
  var y = x;
  y.id = 3;
  let b = ref pool[0];
  let k = b.key;
  let s = items[0..1];
  print (count pool) " " x.id " " y.id " " first.id " " k " " s.len "\n";
  exit 0;
};
