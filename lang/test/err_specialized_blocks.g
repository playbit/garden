-- expect: E004 take:0 Limit more than 4 block parameters
-- The declared signature has four blocks. Substitution gives x a
-- function type too, so the instance would need a fifth binding.
fn fake -> (fn) = loop { }
fn take x T, a (fn), b (fn), c (fn), d (fn) = d ()
fn main = take (fake ()) { } { } { } { }
