-- expect: E014 main:5 Immutable p is a let reference
global other int

fn main = {
  var n = 12
  let p = Some (Some (ref n))
  assert p
  assert p
  p = ref other
}
