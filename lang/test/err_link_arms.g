-- expect: E023 a:1 Link a link into h is stored in x
-- expect: E023 b:1 Link a link into h is stored in x
-- expect: E023 c:1 Link a link into h is stored in x
-- expect: E023 d:1 Link the result holds a link into h
-- expect: E023 e:2 Link the value is in h, not x
-- expect: E023 both:1 Link links into two roots in one value
-- expect: E023 both:1 Link a link into g is stored in x
-- expect: E023 other:1 Link the value is in g, not h
-- An arm that holds no link does not hide the link of another arm
-- (lang.md 5). Each value below may hold a link into a global, whichever
-- arm comes first, and is stored or returned as a value of its own, E023.
-- Joining links into two globals is E023 too (both). A field of a global
-- takes a link into itself (own) and none into another global (other).
type OL = rec v int, nx opt link int
global g OL
global h OL
fn cond -> bool = true
fn a = { let x = OL { v = 0, nx = if cond () then ref h.v else None }; print x.v }
fn b = { let x = OL { v = 0, nx = if cond () then None else ref h.v }; print x.v }
fn c = { let x = OL { v = 0, nx = match 3 { 1 => ref h.v; _ => None } }; print x.v }
fn d -> OL = OL { v = 0, nx = if cond () then None else ref h.v }
fn e = { var x = OL { 0, None }; x.nx = if cond () then None else ref h.v; print x.v }
fn both = { let x = OL { v = 0, nx = if cond () then None else (if cond () then ref g.v else ref h.v) }; print x.v }
fn own = { h.nx = if cond () then None else ref h.v }
fn other = { h.nx = if cond () then None else ref g.v }
fn main = { a (); b (); c (); print (d ()).v; e (); both (); own (); other () }
