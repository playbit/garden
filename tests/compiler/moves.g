-- run: moved records
type Inner = rec a cap Memory, b opt cap Memory
type Pair = rec x Inner, y cap Memory
fn fresh -> Pair = {
  let a = try memcreate 4096
  let b = memcreate 8192
  Pair { Inner { a, b }, try memcreate 12288 }
}
fn takeall p Pair, early bool = {
  if early then return
  assert memsize p.x.a == 4096 && memsize p.y == 12288
}
fn main = {
  for i in 0..4096 {
    var p = fresh ()
    if i % 2 == 0 then p = fresh ()
    takeall p (i % 3 == 0)
    let q = memcreate 4096
    if let h = q then {
      assert memsize h == 4096
      if i % 7 == 0 then continue
      if i % 2 == 0 then drop h
    }
  }
  print "moved records\n"
}
