-- The local count hides the global count, which the function does not reach.

global count int = side ();

fn side -> int = { write "side\n"; 1; };

fn total n int -> int = {
  var count = 0;
  for i in 0..n { count = count + i; };
  count + fold n 0 { acc k => acc + k; };
};
