-- expect: ok
-- run: 3.14 6.0 0.0 1
-- run: 7 3 abc 2
-- run: 4 none
-- A packed record (lang.md 2, "Types"): a rec whose last field is a packed
-- enum, built from each variant and matched, through a reference too; a
-- sized enum, one variant holding an arr, built and matched; an opt of a
-- sized value, Some and None, narrowed by if let and matched.
type Shape = enum Circle r float | Rect w float, h float | Dot
type Pick = rec id int, s packed Shape
type Text = enum Str s arr byte | Num n int
fn area s Shape -> float = match s { Circle r => 3.14 * r * r; Rect w h => w * h; Dot => 0 }
fn parea p ref Pick -> float = match p.s { Circle r => 3.14 * r * r; Rect w h => w * h; Dot => 0 }
fn size t ref Text -> int = match t { Str s => s.len; Num n => n }
fn describe o opt arr byte -> int = {
  var data = if o then { o } else return 0
  data[0] = 0
  if let s = o then assert s[0] != 0
  data.len
}
fn pick o opt arr byte -> arr byte = {
  if let s = o then s else copy "none"
}
fn main = {
  var a = Pick { 1, Circle { 1 } }
  var b = Pick { 2, Rect { 2, 3 } }
  var c = Pick { 3, Dot }
  print (parea a) " " (parea b) " " (parea c) " " a.id "\n"
  a = Pick { 4, Rect { 1, 1 } }
  var x = Str { copy "abc" }
  var y = Num { 7 }
  let name = match x { Str s => s; Num _ => copy "num" }
  print (size y) " " (size x) " " name " " (match x { Str _ => 2; Num _ => 1 }) "\n"
  let k = describe (Some (copy "four"))
  print k " " (pick None) "\n"
  assert (parea a) == 1.0 && (describe None) == 0
  exit 0
}
