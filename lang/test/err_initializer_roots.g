-- expect: E021 ge:1 RootEscapes gl joined with a temporary
-- The roots of a global's initializer are checked as a function's are:
-- the row of a local leaves its block.
type Row = rec n int, s str
type Box = rec k int, r Row
fn box -> Box = { panic "x" }
fn cond -> bool = true
global gl Row
global ge Row = if cond () then { let b = box (); b.r } else gl
fn main = { let _ = ge.n }
