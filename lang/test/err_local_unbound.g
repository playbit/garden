-- expect: E015 take:2 Escape a function-typed value has no block to call
global empty (fn -> int)
fn take x T, make (fn -> T) -> int = {
  let y = make ()
  y ()
}
fn main = { assert (take empty { empty }) == 7 }
