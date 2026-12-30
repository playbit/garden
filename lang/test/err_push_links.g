-- expect: E023 b:1 Link a link into g is stored in gb
-- expect: E023 e:1 Link a link into g is stored in b
-- expect: E023 f:3 Link a link into g is stored in the value
-- A buffer keeps what is pushed to it, so a pushed link is a stored one
-- (lang.md 5): into the buffer's own global it is kept (a), into another
-- global or from a local buffer it is E023, also through a parameter.
type OL = rec v int, nx opt link int
global g OL
global gb buffer OL
fn cond -> bool = true
fn a = { push gb (OL { 0, None }); push gb (OL { 1, ref gb[0].v }); print gb.len }
fn b = { push gb (OL { 1, ref g.v }); print gb.len }
fn c = { var b = buffer OL; push b (OL { 0, None }); push b (OL { 1, ref b[0].v }); print b.len }
fn d b ref buffer OL = { push b (OL { 0, None }); push b (OL { 1, ref b[0].v }) }
fn e b ref buffer OL = { push b (OL { 1, ref g.v }) }
fn f = { var b = buffer OL; var c = buffer OL; push (if cond () then ref b else ref c) (OL { 1, ref g.v }) }
fn main = { a (); b (); c (); d (ref gb); e (ref gb); f () }
