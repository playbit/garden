-- tests.tree: the binary search tree of lang.md 2 in one grow-only array
-- (docs/lang_plan.md A5): a fixed set of keys inserted, the pool growing
-- between the links stored into it, then an in-order walk by successor
-- search, since there is no recursion, which checks that every key is
-- greater than the one before and prints what it checked. Exit 0.
-- run: tree: 12 keys in a pool of 12 nodes, root 50
-- run: tree: 5 10 20 30 40 50 60 65 70 80 90 95
-- run: tree: 12 keys in order

type Node = rec key int, left opt link Node, right opt link Node;

-- The least key greater than key, or None: a descent from the root that
-- keeps the last key it passed on the way left.
fn after pool view Node, key int -> opt int = {
  var cur = ref pool[0];
  var found = false;
  var best = 0;
  loop {
    if key < cur.key then {
      best = cur.key;
      found = true;
      if let l = cur.left then cur = l else break;
    } else {
      if let r = cur.right then cur = r else break;
    };
  };
  if found then Some best else None;
};

fn insert pool ref buffer Node, key int = {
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

-- The least key: leftmost from the root.
fn least pool view Node -> int = {
  var cur = ref pool[0];
  loop { if let l = cur.left then cur = l else return cur.key; };
};

fn main = {
  var pool = buffer Node;
  let keys = arr 14 int;
  var ks = keys;
  ks[0] = 50;
  ks[1] = 30;
  ks[2] = 70;
  ks[3] = 20;
  ks[4] = 40;
  ks[5] = 60;
  ks[6] = 80;
  ks[7] = 10;
  ks[8] = 90;
  ks[9] = 5;
  ks[10] = 95;
  ks[11] = 65;
  ks[12] = 30;
  ks[13] = 50;
  for k in ks { insert pool k; };
  let root = ref pool[0];
  print "tree: 12 keys in a pool of " pool.len " nodes, root " root.key "\n";
  var k = least pool;
  var n = 1;
  print "tree: " k;
  loop {
    if let m = after pool k then { assert m > k; k = m; n = n + 1; print " " k; } else break;
  };
  print "\n";
  assert n == 12 && pool.len == 12;
  print "tree: " n " keys in order\n";
  exit 0;
};
