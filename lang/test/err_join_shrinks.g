-- expect: E021 a:1 RootEscapes gl joined with a temporary
-- expect: E021 b:1 RootEscapes gl joined with a temporary
-- expect: E021 c:1 RootEscapes gl joined with a temporary
-- expect: E021 c:1 RootEscapes gl joined with a temporary
-- expect: E021 d:1 RootEscapes gl joined with a temporary
-- expect: E021 e:1 RootEscapes gl joined with a temporary
-- expect: E021 f:1 RootEscapes gl joined with a temporary
-- expect: E021 g:2 RootEscapes gl joined with b
-- expect: E021 h:1 RootEscapes gl joined with p
-- expect: E021 i:1 RootEscapes gl joined with gm
-- expect: E021 l:1 RootEscapes gl joined with a temporary
-- expect: E021 n:1 RootEscapes gl joined with a temporary
-- A value joined from several arms has one root. A global that can shrink
-- joins no other root (lang.md 5): each join of one is told where the arms
-- meet, the global first, against a temporary (a to f), a binding (g), a
-- parameter (h), another global (i) or a field taken out of a block (l,
-- n). Arms of one root join (j), and so do two temporaries (k).
type Row = rec n int, s str
type Box = rec k int, r Row
fn see x T = 0
fn cond -> bool = true
fn num -> int = 1
fn row -> Row = { panic "x" }
fn box -> Box = { panic "x" }
fn task_row -> task Row = { panic "x" }
fn opt_row -> opt Row = { panic "x" }
fn app x T, f (fn T -> T) -> T = f x
global gl Row
global gm Row
global gb buffer int
fn a = { let v = if cond () then gl else row (); see v }
fn b = { let v = if cond () then row () else gl; see v }
fn c = { let v = match num () { 0 => gl; 1 => { let t = task_row (); try await t }; _ => gl }; see v }
fn d = { let v = match num () { 0 => row (); 1 => try opt_row (); _ => gl }; see v }
fn e = { let v = if cond () then gl else Row { 1, "abc" }; see v }
fn f = { let v = if cond () then gl else app (row ()) { it }; see v }
fn g = { let b = row (); let v = if cond () then b else gl; see v }
fn h p Row = { let v = if cond () then gl else p; see v }
fn i = { let v = if cond () then gl else gm; see v }
fn j = { let v = if cond () then gb else gb; see v.len }
fn k = { let v = if cond () then row () else row (); see v }
fn l = { let v = if cond () then { let b = box (); b.r } else gl; see v }
fn n = { let v = match num () { 0 => gl; _ => { let b = box (); see b; b.r } }; see v }
fn main = { a (); b (); c (); d (); e (); f (); g (); h gl; i (); j (); k (); l (); n () }
