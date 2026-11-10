-- The six decimals of a float below 9e12: the scaled integer's low digits,
-- zero-padded, trailing zeros trimmed to one.
fn printfrac scaled int = {
  var buf = fix 6 byte;
  var f = scaled % 1000000;
  var i = 6;
  loop { i = i - 1; buf[i] = digit (f % 10); f = f / 10; if i == 0 then break; };
  var n = 6;
  while n > 1 && buf[n - 1] == 48 { n = n - 1; };
  printbytes ".";
  printbytes buf[0..n];
};
