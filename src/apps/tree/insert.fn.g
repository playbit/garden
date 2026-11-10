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
