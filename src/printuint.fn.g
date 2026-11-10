fn printuint n u64 = {
  var buf = fix 20 byte;
  var i = 20;
  var m = n;
  loop { i = i - 1; buf[i] = udigit (m % 10); m = m / 10; if m == 0 then break; };
  printbytes buf[i..20];
};
