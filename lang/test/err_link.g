-- expect: E023 f:5 Link b is in other, not pool
-- expect: E023 f:8 Link node.left is read from a copy
-- expect: E023 f:10 Link n.left is read from a copy
-- expect: E023 f:11 Link n is a copy of Node, which holds links
-- expect: E023 f:12 Link a link into pool is stored in m
-- A link target must be in the same array or pool as the link (lang.md
-- 2): a reference into another buffer is refused. Decision: a link is an
-- offset from its own field, so a value that holds links is read and
-- written in place; a copy of it, by for, let or copy, is pinned: its
-- links are not read and it is not stored, pushed, sent or returned, and
-- a construction with a link into a pool is only stored into that pool.
type Node = rec key int, left opt link Node, right opt link Node;
fn f = {
  var pool = buffer Node;
  var other = buffer Node;
  let a = push pool Node { 1, None, None };
  let b = push other Node { 2, None, None };
  a.left = b;
  let c = push pool Node { 3, None, None };
  a.right = c;
  for node in pool { let l = node.left; };
  let n = copy a;
  let l = n.left;
  push other n;
  let m = Node { 4, c, None };
};
