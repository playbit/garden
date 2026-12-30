-- expect: E021 e:2 RootEscapes x -> the coroutine
-- expect: E021 f:2 RootEscapes a -> the coroutine
-- expect: E021 g:2 RootEscapes x -> the coroutine
-- expect: E021 h:1 RootEscapes x -> the block's value
-- expect: E021 k:2 RootEscapes a block -> the coroutine
-- What a started function is given is checked where it is started, by the
-- root of each argument (err_go_borrows): static data (a, b),
-- a result, which moves (c, d), and globals (i) are kept. A binding (e), a
-- slice of one (f) and the shorter-lived of two (g, h) are E021. A block is E021 as such (k).
type Item = rec v int
global gi Item
global gj Item
fn cond -> bool = true
fn mk -> str = "x"
fn take x str -> int = x.len
fn at0 x ref int -> int = copy x
fn pick a ref int, b ref int -> ref int = if cond () then a else b
fn run n int, f (fn int -> int) -> int = f n
fn a = { let t = spawn coro take (if cond () then "abc" else "d"); let _ = await t }
fn b = { let t = spawn coro take "abc"[0..2]; let _ = await t }
fn c = { let t = spawn coro take (mk ()); let _ = await t }
fn d = { let t = spawn coro take (if cond () then "abc" else mk ()); let _ = await t }
fn e = { var x = 1; let t = spawn coro at0 (ref x); let _ = await t }
fn f = { let a = encode 6; let t = spawn coro take a[0..2]; let _ = await t }
fn g = { var x = 1; let t = spawn coro at0 (pick (ref gi.v) (ref x)); let _ = await t }
fn h = { let t = spawn coro at0 (if cond () then ref gi.v else { var x = 2; ref x }); let _ = await t }
fn i = { let t = spawn coro at0 (pick (ref gi.v) (ref gj.v)); let _ = await t }
fn k = { let x = 1; let t = spawn coro run 3 { it + x }; let _ = await t }
fn main = { a (); b (); c (); d (); e (); f (); g (); h (); i (); k () }
