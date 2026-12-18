-- run: -128 -32768 -2147483648 -9223372036854775808
-- run: 255 65535 4294967295 18446744073709551615
-- run: -3 -1 3 -1 1 0 true false
-- run: 3 12 -21 32768 4294967296
-- run: in inner out ok
-- run: skip true true
-- run: loop 43
fn signed a i8, b i16, c i32, d int = {
  print a " " b " " c " " d "\n"
}
fn unsigned a byte, b u16, c u32, d u64 = {
  print a " " b " " c " " d "\n"
}
fn divide x int, y int, z u64 = {
  print (x / y) " " (x % y) " " (x / -y) " " (x % -y) " "
  print (z / z) " " (z % z) " " (z > 1) " " (z < 1) "\n"
}
fn arithmetic x i8, y i16, z i32, u u16, v u32 = {
  print (x + 5) " " (y - 8) " " (z * 7) " " (u << 15) " " (u64 v + 1) "\n"
}
fn inner -> str = {
  write "inner "
  "ok"
}
fn guard x int -> bool = 1 / x == 0
fn loops -> int = {
  var s = 0
  for i in 0..20 {
    if i == 1 then continue
    if i == 2 then continue
    if i == 8 then break
    if i == 9 then break
    s = s + i
  }
  var i = 0
  loop {
    i = i + 1
    if i < 5 then continue
    if i > 7 then break
    s = s + i
  }
  s
}
fn main = {
  assert -(-1) == 1 && -(-(-9223372036854775808)) == -9223372036854775808
  signed (-128) (-32768) (-2147483648) (-9223372036854775808)
  unsigned 255 65535 4294967295 18446744073709551615
  divide (-7) 2 18446744073709551615
  arithmetic (-2) 20 (-3) 1 4294967295
  write "in "
  print "out " (inner ()) "\n"
  print "skip " (true || guard 0) " " (!(false && guard 0)) "\n"
  print "loop " (loops ()) "\n"
  exit 0
}
