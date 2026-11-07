-- expect: ok
-- match, narrowing, literals typed by context, two results and named
-- construction (lang.md 2 and 4).
type Shape = enum Circle r float | Rect w float, h float | Dot;
type Item = rec id int, w float;
fn area s Shape -> float = match s { Circle r => 3.14 * r * r; Rect w h => w * h; Dot => 0; };
fn divmod a int, b int -> int, int = a / b, a % b;
fn pick o opt int -> int = match o { Some x => x; None => 0; };
fn narrow o opt int -> int = { if o then return o; assert o; o + 1; };
fn widths a byte, b i8, c u64, d f32 -> f32 = d;
fn main = {
  let q, r = divmod 7 2;
  let s = area (Rect { w = 2, h = 3 });
  let item = Item { id = q, w = 0 };
  let n = narrow (Some r);
  let z = pick None;
  let m = Some 3;
  if let v = m then print v "\n" else print "none\n";
  let w = widths 255 (-128) 0 1;
  let d = Dot;
  let circle = Circle { 1 };
  let both = if q > 0 then area d else area circle;
  print q " " r " " s " " n " " z " " item.w " " w " " both "\n";
  exit 0;
};
