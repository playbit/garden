fn printint n int = {
  var buf = fix 20 byte;
  var i = 20;
  var m = n;
  if n < 0 then printbytes "-";
  loop {
    let d = m % 10;
    i = i - 1;
    buf[i] = digit (if d < 0 then -d else d);
    m = m / 10;
    if m == 0 then break;
  };
  printbytes buf[i..20];
};
