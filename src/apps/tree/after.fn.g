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
