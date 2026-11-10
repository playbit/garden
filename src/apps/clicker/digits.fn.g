fn digits t ref bound 64 byte, v int = {
  var d = fix 20 byte;
  var m = 20;
  var x = v;
  loop { m = m - 1; d[m] = digit (x % 10); x = x / 10; if x == 0 then break; };
  for k in m..20 { push t d[k]; };
};
