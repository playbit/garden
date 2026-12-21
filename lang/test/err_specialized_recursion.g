-- expect: E017 main:1 Recursion main -> take -> main
-- Substitution makes x function-typed, but the literal belongs to f.
fn fake -> (fn) = loop { }
fn take x T, f (fn) = f ()
fn main = take (fake ()) { main () }
