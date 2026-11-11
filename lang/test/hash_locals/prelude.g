-- hash_locals: a.total, b.total and c.total differ only in the names of
-- their locals, a.other only in its own name.

fn fold n int, z int, f (fn int, int -> int) -> int = {
  var acc = z;
  for i in 0..n { acc = f acc i; };
  acc;
};
