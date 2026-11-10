fn pong mem cap Memory, a rchan int, b wchan int = {
  let bytes = map mem;
  for i in 0..WORDS { assert load int bytes (i * 8) == pattern i; };
  print "pong: the pattern checks out\n";
  for v in a { try send b (v + 1); };
  print "pong: ok\n";
};
