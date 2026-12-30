-- expect: ok
-- An option of an option of a ref is a borrow itself, not a value that one
-- could view, so what a call gives of it goes on to the caller.
fn relay p opt opt ref int -> opt opt ref int = p
fn forward p opt opt ref int -> opt opt ref int = relay p

fn main = {
  var y = 1
  if let p = forward (Some (Some (ref y))) then {
    if let q = p then print q
  }
}
