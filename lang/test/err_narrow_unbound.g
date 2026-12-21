-- expect: E015 take:1 Escape a function-typed value has no block to call
global empty opt (fn -> int)
fn take x T, f (fn -> int) -> int = if x then x () else f ()
fn main = { let _ = take empty { 7 } }
