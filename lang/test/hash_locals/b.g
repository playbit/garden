fn total m int -> int = {
  var s = 0;
  for j in 0..m { s = s + j; };
  s + fold m 0 { x y => x + y; };
};
