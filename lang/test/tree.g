-- expect: ok
-- stacks: stacks 1
-- stacks: fn insert none
-- stacks: fn main 0..0 pool=0
-- The binary search tree in one grow-only array (lang.md 2, "Binding and
-- references"), as written there, with a main that grows it: the pool is
-- the one growable value and the only stack, insert grows it through its
-- reference parameter and needs none of its own, cur and leaf are rooted
-- in the pool, and the links stored into it are into the pool.
type Node = rec key int, left opt link Node, right opt link Node;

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

fn main = {
  var pool = buffer Node;
  insert pool 5;
  insert pool 3;
  insert pool 8;
  print pool.len "\n";
  exit 0;
};
