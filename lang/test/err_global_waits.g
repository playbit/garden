-- expect: E022 a:2 Shrunk gxs under r across a suspension point
-- expect: E022 b:2 Shrunk gxs under r across a suspension point
-- expect: E022 c:2 Shrunk gxs under r across a suspension point
-- expect: E022 d:2 Shrunk gxs under r across a suspension point
-- expect: E022 e:2 Shrunk gxs under r across a suspension point
-- expect: E022 f:2 Shrunk gm under v across a suspension point
-- expect: E022 g:2 Shrunk gxs under s across a suspension point
-- expect: E022 h:2 Shrunk gxs under r across a suspension point
-- expect: E022 k:1 Shrunk gxs under argument 1 across a suspension point
-- expect: E022 each:2 Shrunk gxs under r across a suspension point
-- expect: E021 n:1 RootEscapes gxs -> the coroutine
-- expect: E021 p:1 RootEscapes gm -> the coroutine
-- expect: E022 q:2 Shrunk pxs under r across a suspension point
-- expect: E022 r:2 Shrunk gxs under x across a suspension point
-- expect: E022 w:1 Shrunk gxs under a reference into it held elsewhere across a suspension point
-- expect: E022 z:2 Shrunk gxs under r across a suspension point
-- expect: E021 cr:1 RootEscapes gxs -> the coroutine's result
-- expect: E022 tw:2 Shrunk gxs under r across a suspension point
-- In a program that starts a coroutine, another may run at a suspension
-- point and shrink a global (lang.md 4, "Suspension points are words"),
-- so a reference into a global that can shrink is not held across one:
-- a recv (a), a send (b), an await (c), a select without default (d), a
-- for over a channel (e), a spawn (r) and a call that suspends (h); a
-- view of a Memory global (f), a slice (g) and a growable persistent
-- root (q) likewise. An argument of a call that suspends (k) and a
-- reference held across a block that suspends (m) are E022 too, and an
-- argument of spawn coro is E021 (n, p), since the coroutine holds it from its
-- start, and so is an earlier argument of a call whose later argument
-- suspends (w). A reference held across a call whose block suspends is
-- said once, at the call (z). Nor is one a coroutine's result, which
-- its await gives without a root (cr); one into a global that cannot
-- shrink is clean (cf). A reference among a call's two results is held
-- as one alone is (tw). The reference taken again after the
-- suspension point (s), a
-- select with default (t), a reference into a global that cannot shrink
-- (u) and a copy given to spawn coro (v) are clean.
type Item = rec id int, w float
global gxs buffer Item
global gfix arr 4 Item
global gm cap Memory = try memcreate 4096
persist pxs buffer Item
fn reads r ref Item -> float = r.w
fn readv x view byte -> u32 = load u32 x 0
fn copyi x Item -> float = x.w
fn waits rx rchan int = { let _ = try recv rx; }
fn holds r ref Item, rx rchan int = { let _ = try recv rx; r.w = 2; }
fn each n int, f (fn int -> bool) = { let r = ref gxs[0]; for i in 0..n { let _ = f i; }; r.w = 2; }
fn cell = {}
fn a rx rchan int = { let r = ref gxs[0]; let _ = try recv rx; r.w = 2; }
fn b tx wchan int = { let r = ref gxs[0]; try send tx 1; r.w = 2; }
fn c t task int = { let r = ref gxs[0]; let _ = await t; r.w = 2; }
fn d rx rchan int = { let r = ref gxs[0]; select { recv rx _ => r.w = 2; }; }
fn e rx rchan int = { let r = ref gxs[0]; for _ in rx { r.w = 2; }; }
fn f rx rchan int = { let v = try map gm; let _ = try recv rx; store v 0 (u32 1); }
fn g rx rchan int = { let s = gxs[0..1]; let _ = try recv rx; s[0].w = 2; }
fn h rx rchan int = { let r = ref gxs[0]; waits rx; r.w = 2; }
fn k rx rchan int = { holds gxs[0] rx; }
fn m1 rx rchan int = { each 1 { _ => let _ = try recv rx; true; }; }
fn n = { let t = spawn coro reads (gxs[0]); let _ = await t; }
fn p = { let t = spawn coro readv (try map gm); let _ = await t; }
fn q rx rchan int = { let r = ref pxs[0]; let _ = try recv rx; r.w = 2; }
fn r = { let x = ref gxs[0]; let _ = spawn cell cell; x.w = 2; }
fn s rx rchan int = { let _ = try recv rx; let r = ref gxs[0]; r.w = 2; }
fn t rx rchan int = { let r = ref gxs[0]; select { recv rx _ => r.w = 2; default => r.w = 3; }; }
fn u rx rchan int = { let r = ref gfix[0]; let _ = try recv rx; r.w = 2; }
fn v = { let t = spawn coro copyi gxs[0]; let _ = await t; }
fn usew r ref Item, x opt int = { r.w = 2; }
fn each2 n int, f (fn int -> bool) = { for i in 0..n { let _ = f i; }; }
fn w rx rchan int = { usew gxs[0] (recv rx); }
fn z rx rchan int = { let r = ref gxs[0]; each2 1 { _ => let _ = try recv rx; true; }; r.w = 2; }
fn firstg -> ref Item = { push gxs Item { 1, 0 }; ref gxs[0]; }
fn firstf -> ref Item = ref gfix[0]
fn cr = { let t = spawn coro firstg (); let _ = await t; }
fn cf = { let t = spawn coro firstf (); let _ = await t; }
fn twor -> ref Item, int = { push gxs Item { 1, 0 }; ref gxs[0], 1; }
fn tw rx rchan int = { let r, _ = twor (); let _ = try recv rx; r.w = 2; }
