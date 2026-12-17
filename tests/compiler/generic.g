-- run: 3 33 44 3
type Pair A B = rec x A, y B
type Box = rec a byte, p Pair int i32, z byte
fn identity x T -> T = x
fn first p Pair A B -> A = p.x
fn main = {
  var v = Pair { 22, i32 33 }
  v.x = identity 44
  let b = Box { z = 3, p = v, a = 2 }
  var ns = arr 3 int
  ns[2] = first b.p
  print (identity b.z) " " b.p.y " " ns[2] " " ns.len "\n"
}
