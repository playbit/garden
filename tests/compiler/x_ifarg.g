fn count xs arr int -> int = xs.len
fn numbers n int -> arr int = { var xs = buffer int; for i in 0..n { push xs i }; copy xs[0..n] }
fn main = { let a = count (if monotime () > 0 then numbers 3 else numbers 4); print a "\n" }
