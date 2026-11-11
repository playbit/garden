fn other n int -> int = {
  var sum = 0;
  for i in 0..n { sum = sum + i; };
  sum + fold n 0 { acc k => acc + k; };
};

fn total n int -> int = {
  var sum = 0;
  for i in 0..n { sum = sum + i; };
  sum + fold n 0 { acc k => acc + k; };
};
