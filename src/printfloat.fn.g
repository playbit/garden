-- Decision: a float prints with six decimals, trailing zeros trimmed to
-- one, when its magnitude is below 9e12, its integer part alone below
-- 9e18, and as "big" beyond that; "nan" for a NaN.
fn printfloat x float = {
  if x != x then { printbytes "nan"; return; };
  var y = x;
  if y < 0 then { printbytes "-"; y = -y; };
  if y < 9000000000000 then {
    let scaled = trunc (y * 1000000);
    printint (scaled / 1000000);
    printfrac scaled;
    return;
  };
  if y < 9000000000000000000 then { printint (trunc y); return; };
  printbytes "big";
};
