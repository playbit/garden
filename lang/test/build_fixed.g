-- expect: ok
-- run: 3
-- run: 3 1 6.0 1 0 0.0 1.0 0.0 60 30 4 6 true
-- run: 30 4 2 -3 255 0
-- Everything fixed-size that A4 emits (docs/lang_plan.md A4): rec, enum
-- with match, opt narrowed by if, assert, if let and match, two results,
-- globals with and without an initializer, arr n T with indexing, a slice and
-- a view parameter, while, loop, break, continue, a block as a value,
-- short-circuit bools, the narrow widths, print of every kind, and float-to-int conversion.
type Item = rec id int, w float
type Shape = enum Circle r float | Rect w float, h float | Dot
type Pair = rec a Item, b opt int
global count int = 0
global origin Item = Item { 0, 0 }
global flag bool
fn area s Shape -> float = match s { Circle r => 3.14 * r * r; Rect w h => w * h; Dot => 0 }
fn divmod a int, b int -> int, int = a / b, a % b
fn pick o opt int -> int = match o { Some x => x; None => 0 }
fn narrow o opt int -> int = { if o then return o; assert o; o + 1 }
fn widths a byte, b i8, c u64, d f32 -> f32 = d
fn sum xs view int -> int = { var n = 0; for x in xs { n = n + x }; n }
fn fill buf ref arr 4 int = { for i in 0..4 { buf[i] = i * 10 } }
fn change dst view int, before arr 4 int -> int = { dst[1] = 9; before[1] }
fn change_origin before Item -> int = { origin.id = 7; before.id }
fn missing -> T = { panic "unreachable" }
fn main = {
  assert int (if false then missing () else 4) == 4
  assert int (5 / 2 * 2) == 4 && int (float (1 / 0.5)) == 2 && int (1.0 / 0.5) == 2
  assert int (float (if false then 0 else 2.75)) == 2
  assert int (-2.75) == -2 && int (f32 3.75) == 3
  assert int (-9223372036854775808.0) == -9223372036854775808
  let q, r = divmod 7 2
  let s = area (Rect { w = 2, h = 3 })
  let item = Item { id = q, w = 0 }
  let n = narrow (Some r)
  let z = pick None
  let m = Some 3
  if let v = m then print v "\n" else print "none\n"
  let w = widths 255 (-128) 0 1
  let d = Dot
  let circle = Circle { 1 }
  let both = if q > 0 then area d else area circle
  var buf = arr 4 int
  fill buf
  assert change buf buf == 10 && buf[1] == 9
  buf[1] = 10
  assert change_origin origin == 0 && origin.id == 7
  origin.id = 0
  let total = sum buf
  let part = sum buf[1..3]
  var i = 0
  while i < 3 { i = i + 1; if i == 2 then continue; count = count + i }
  loop { if i == 0 then break; i = i - 1 }
  let p = Pair { item, Some 5 }
  let inner = { let x = p.a.id; x * 2 }
  flag = inner > 1 && !(i == 1) || false
  print q " " r " " s " " n " " z " " item.w " " w " " both " " total " " part " " count " " inner " " flag "\n"
  print buf[3] " " buf.len " " (int 2.5) " " (-7 / 2) " " (255 + 0) " " origin.id "\n"
  exit 0
}
