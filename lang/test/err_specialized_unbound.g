-- expect: E015 take:1 Escape a function-typed value has no block to call
global empty (fn -> int)
fn take x T, f (fn -> int) -> int = x ()
fn main = print (take empty { 7 })
