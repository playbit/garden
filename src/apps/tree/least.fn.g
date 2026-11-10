-- The least key: leftmost from the root.
fn least pool view Node -> int = {
  var cur = ref pool[0];
  loop { if let l = cur.left then cur = l else return cur.key; };
};
