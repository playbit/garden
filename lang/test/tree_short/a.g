const LIMIT int = 9;
type Rec = rec n int;
global count Rec = Rec { 1 };
-- The local put hides a.put, so the qualified name is the shortest.
fn keep put int -> int = a.put put + a.LIMIT;
fn put x int -> int = x;
fn width r Rec -> int = r.n;
