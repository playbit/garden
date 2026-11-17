-- expect: E022 trq:1 Shrunk p.items under q
-- expect: E022 a:3 Shrunk b under v
-- expect: E022 c:3 Shrunk m under v
-- expect: E022 d:3 Shrunk b.m under v
-- expect: E022 e:3 Shrunk b under v
-- expect: E022 g:4 Shrunk xs under r
-- expect: E022 h:4 Shrunk xs under r
-- expect: E022 k:3 Shrunk t under v
-- expect: E022 m:3 Shrunk t.b under v
-- expect: E022 n:3 Shrunk o under v
-- expect: E022 p:3 Shrunk b under v
-- expect: E022 q:3 Shrunk b under v
-- expect: E022 s:5 Shrunk p under r
-- expect: E022 w:5 Shrunk r reaches more than one root
-- expect: E022 x:4 Shrunk the value reaches more than one root
-- expect: E021 z:3 RootEscapes y -> r
-- expect: E022 y1:3 Shrunk xs under r
-- expect: E022 y2:5 Shrunk x.m under r
-- expect: E022 y3:4 Shrunk x.m under v
-- expect: E021 y4:3 RootEscapes y -> r
-- What a function shrinks through a ref parameter it shrinks at every
-- call, of the argument (lang.md 2, "Binding and references"): a whole
-- value written through it (a, e), a Memory capability replaced (c, d),
-- a trim (g) and a whole new growable value (h), directly or through a
-- callee it passes the parameter to (k). The shrink is per field when
-- the argument is a binding's whole: replacing t.a leaves a view of t.b
-- alive (j, as apps.compositor.rungpu holds its Display's views while
-- its callees replace tables beside it), replacing t.b does not (k, m);
-- deeper, a field of a field counts as its first-level field (n). A
-- function's argument that is no place shrinks the root it reaches (p),
-- and a call through a block parameter shrinks the whole of what each
-- ref argument reaches, since the block is the caller's to write (q).
-- In one function, a whole growable value written through a ref binding
-- is a shrink as the trim is (s). A callee that only reads through its
-- ref parameter shrinks nothing (u). A reference read out of a field is
-- the whole binding's, since it may point into another field (trq). A
-- reference that may reach either of two roots, a join (w) or the result
-- of a function that returns either of its parameters (x), shrinks
-- neither, and the result is bounded by both arguments (z); the root it
-- kept, the shorter-lived, does not hide it from a shrink of the other
-- (y1, and y2 through a view mapped from it), and a view mapped through
-- a returned reference is rooted where it points (y3). A record built of
-- references to two parameters is bounded by both (y4).
type Item = rec id int, w float;
type Both = rec m cap Memory, n int;
type Two = rec a cap Memory, b cap Memory;
type Outer = rec two Two, n int;
type S = rec r opt ref Item, items buffer Item;
fn reset p ref Both = { p = Both { try memcreate 4096, 2 }; };
fn setm p ref cap Memory = { p = try memcreate 4096; };
fn setf p ref Both = { p.m = try memcreate 4096; };
fn tr p ref buffer Item = { trim p; };
fn re p ref buffer Item = { p = buffer Item; };
fn seta p ref Two = { p.a = try memcreate 4096; };
fn pass p ref Two = { seta p; };
fn deep p ref Outer = { p.two.a = try memcreate 4096; };
fn maybe p opt ref Both = { if let q = p then q = Both { try memcreate 4096, 2 }; };
fn visit p ref Both, f (fn ref Both -> bool) = { let k = f p; };
fn look p ref Both -> int = p.n;
fn trq p ref S = { if let q = p.r then { trim p.items; q.w = 1; }; };
fn pick p ref Both, q ref Both, c bool -> ref Both = if c then p else q;
fn pickv p ref buffer Item, q ref buffer Item, c bool -> ref buffer Item = if c then p else q;
fn early p ref Both, q ref Both, c bool -> ref Both = { if c then return p; q; };
type P2 = rec a ref Item, b ref Item;
fn mk p ref Item, q ref Item -> P2 = P2 { p, q };
fn a = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; reset b; store v 0 (u32 1); };
fn c = { var m = try memcreate 4096; let v = try map m; setm m; store v 0 (u32 1); };
fn d = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; setm b.m; store v 0 (u32 1); };
fn e = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; setf b; store v 0 (u32 1); };
fn g = { var xs = buffer Item; push xs Item { 1, 0 }; let r = ref xs[0]; tr xs; r.w = 2; };
fn h = { var xs = buffer Item; push xs Item { 1, 0 }; let r = ref xs[0]; re xs; r.w = 2; };
fn j = { var t = Two { try memcreate 4096, try memcreate 4096 }; let v = try map t.b; pass t; store v 0 (u32 1); };
fn k = { var t = Two { try memcreate 4096, try memcreate 4096 }; let v = try map t.a; pass t; store v 0 (u32 1); };
fn m = { var t = Two { try memcreate 4096, try memcreate 4096 }; let v = try map t.b; setm t.b; store v 0 (u32 1); };
fn n = { var o = Outer { Two { try memcreate 4096, try memcreate 4096 }, 1 }; let v = try map o.two.b; deep o; store v 0 (u32 1); };
fn p = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; maybe (Some (ref b)); store v 0 (u32 1); };
fn q = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; visit b { x => true; }; store v 0 (u32 1); };
fn s = { var xs = buffer Item; push xs Item { 1, 0 }; let r = ref xs[0]; let p = ref xs; p = buffer Item; r.w = 2; };
fn u = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; let x = look b; store v 0 (u32 1); };
fn w c bool = { var x = Both { try memcreate 4096, 1 }; var y = Both { try memcreate 4096, 1 }; let v = try map y.m; let r = if c then ref x else ref y; reset r; store v 0 (u32 1); };
fn x c bool = { var x = Both { try memcreate 4096, 1 }; var y = Both { try memcreate 4096, 1 }; let v = try map y.m; reset (pick x y c); store v 0 (u32 1); };
fn z = { var x = Both { try memcreate 4096, 1 }; var r = ref x; { var y = Both { try memcreate 4096, 1 }; r = pick x y false; }; r.n = 1; };
fn y1 c bool = { var xs = buffer Item; push xs Item { 1, 0 }; if c then { var ys = buffer Item; push ys Item { 1, 0 }; let r = pickv xs ys c; trim xs; r[0].w = 1; }; };
fn y2 c bool = { var x = Both { try memcreate 4096, 1 }; var y = Both { try memcreate 4096, 1 }; let r = if c then ref x else ref y; let v = try map r.m; setm x.m; store v 0 (u32 1); };
fn y3 c bool = { var x = Both { try memcreate 4096, 1 }; var y = Both { try memcreate 4096, 1 }; let v = try map (early x y c).m; setm x.m; store v 0 (u32 1); };
fn y4 = { var x = Item { 1, 0 }; var r = mk x x; { var y = Item { 2, 0 }; r = mk x y; }; r.b.w = 1; };
