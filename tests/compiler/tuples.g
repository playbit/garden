-- run: 255 -300 9
-- run: -128 70000 33
type Pair = rec x i8, y i32
fn pack a i8, b i32, c byte -> Pair, byte = Pair { a, b }, c
fn expand p Pair, c byte -> i8, i32, byte = p.x, p.y, c
fn pass n i32 -> i8, i32, byte = {
  let p, c = pack (-128) n 33
  expand p c
}
fn main = {
  let a, b = pack 9 (-300) 255
  let x, y, z = pass 70000
  var packed = Some ({ a, b })
  let slot = ref packed
  let value = copy slot
  let left, right = try value
  assert left.x == 9 && left.y == -300 && right == 255
  print b " " a.y " " a.x "\n"
  print x " " y " " z "\n"
  exit 0
}
