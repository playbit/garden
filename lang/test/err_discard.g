-- expect: E013 f:2 Discarded bool
-- expect: E013 g:1 Discarded opt int
-- expect: E013 h:1 Discarded bool
-- A bool or opt result cannot be discarded (lang.md 4): send ch v; alone,
-- recv ch; alone, a comparison as a statement.
fn f ch chan int = { let v = 1; send ch v; };
fn g ch chan int = { recv ch; };
fn h x int = { x == 1; };
