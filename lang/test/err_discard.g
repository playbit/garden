-- expect: E013 f:2 Discarded bool
-- expect: E013 g:1 Discarded opt int
-- expect: E013 h:1 Discarded bool
-- expect: E013 k:2 Discarded wchan int
-- A bool or opt result cannot be discarded (lang.md 4): send ch v; alone,
-- recv ch; alone, a comparison as a statement; nor can a value holding a
-- handle, which nothing would drop: a clone alone.
fn f ch wchan int = { let v = 1; send ch v; };
fn g ch rchan int = { recv ch; };
fn h x int = { x == 1; };
fn k = { let tx, rx = channel int; clone tx; };
