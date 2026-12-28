-- expect: E022 trq:1 Shrunk p.items under q
-- expect: E022 a:3 Shrunk b under v
-- expect: E022 c:3 Shrunk m under v
-- expect: E022 d:3 Shrunk b.m under v
-- expect: E022 e:3 Shrunk b under v
-- expect: E022 g:4 Shrunk xs under r
-- expect: E022 h:4 Shrunk xs under r
-- expect: E022 k:3 Shrunk t under v
-- expect: E022 m1:3 Shrunk t.b under v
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
-- expect: E022 bk:1 Shrunk the value is returned by body
-- expect: E022 ym:3 Shrunk x under v
-- expect: E022 yn:3 Shrunk x under v
-- expect: E022 yi:3 Shrunk x.b under v
-- expect: E022 yj:3 Shrunk x under v
-- expect: E022 gm:2 Shrunk r.m reaches more than one root
-- expect: E022 gi:2 Shrunk r.items reaches more than one root
-- expect: E022 nested_local:6 Shrunk p is read out of p
-- expect: E022 nested_call:3 Shrunk m under v
-- expect: E022 nested_part:4 Shrunk box.items[] is read out of box
-- What a function shrinks through a ref parameter it shrinks at every
-- call, of the argument (lang.md 2, "Binding and references"): a whole
-- value written through it (a, e), a Memory capability replaced (c, d),
-- a trim (g) and a whole new growable value (h), directly or through a
-- callee it passes the parameter to (k). The shrink is per field when
-- the argument is a binding's whole: replacing t.a leaves a view of t.b
-- alive (j, as sys.compositor.rungpu holds its Display's views while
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
-- references to two parameters is bounded by both (y4). Nothing is
-- shrunk through a reference to either of two places in one global (gm,
-- gi), or through what a block's call returns, the caller's storage,
-- which the caller is not told of (bk, bkc's view of x). A view mapped
-- through a match's reference is rooted where the reference points (ym),
-- an arm's of an unstored scrutinee too (yn), and an if's of two fields
-- of one binding, which reaches both: mapped (yi), or written through
-- (yj); of one field it reaches that field alone (yk).
type Item = rec id int, w float
type Both = rec m cap Memory, n int
type Two = rec a cap Memory, b cap Memory
type Outer = rec two Two, n int
type S = rec r opt ref Item, items buffer Item
fn reset p ref Both = { p = Both { try memcreate 4096, 2 }; }
fn setm p ref cap Memory = { p = try memcreate 4096; }
fn setf p ref Both = { p.m = try memcreate 4096; }
fn tr p ref buffer Item = { trim p; }
fn re p ref buffer Item = { p = buffer Item; }
fn seta p ref Two = { p.a = try memcreate 4096; }
fn pass p ref Two = { seta p; }
fn deep p ref Outer = { p.two.a = try memcreate 4096; }
fn maybe p opt ref Both = { if let q = p then q = Both { try memcreate 4096, 2 }; }
fn visit p ref Both, f (fn ref Both -> bool) = { let _ = f p; }
fn look p ref Both -> int = p.n
fn trq p ref S = { if let q = p.r then { trim p.items; q.w = 1; }; }
fn pick p ref Both, q ref Both, c bool -> ref Both = if c then p else q
fn pickv p ref buffer Item, q ref buffer Item, c bool -> ref buffer Item = if c then p else q
fn early p ref Both, q ref Both, c bool -> ref Both = { if c then return p; q; }
type P2 = rec a ref Item, b ref Item
fn mk p ref Item, q ref Item -> P2 = P2 { p, q }
fn a = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; reset b; store v 0 (u32 1); }
fn c = { var m = try memcreate 4096; let v = try map m; setm m; store v 0 (u32 1); }
fn d = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; setm b.m; store v 0 (u32 1); }
fn e = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; setf b; store v 0 (u32 1); }
fn g = { var xs = buffer Item; push xs Item { 1, 0 }; let r = ref xs[0]; tr xs; r.w = 2; }
fn h = { var xs = buffer Item; push xs Item { 1, 0 }; let r = ref xs[0]; re xs; r.w = 2; }
fn j = { var t = Two { try memcreate 4096, try memcreate 4096 }; let v = try map t.b; pass t; store v 0 (u32 1); }
fn k = { var t = Two { try memcreate 4096, try memcreate 4096 }; let v = try map t.a; pass t; store v 0 (u32 1); }
fn m1 = { var t = Two { try memcreate 4096, try memcreate 4096 }; let v = try map t.b; setm t.b; store v 0 (u32 1); }
fn n = { var o = Outer { Two { try memcreate 4096, try memcreate 4096 }, 1 }; let v = try map o.two.b; deep o; store v 0 (u32 1); }
fn p = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; maybe (Some (ref b)); store v 0 (u32 1); }
fn q = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; visit b { _ => true; }; store v 0 (u32 1); }
fn s = { var xs = buffer Item; push xs Item { 1, 0 }; let r = ref xs[0]; let p = ref xs; p = buffer Item; r.w = 2; }
fn u = { var b = Both { try memcreate 4096, 1 }; let v = try map b.m; let _ = look b; store v 0 (u32 1); }
fn w c bool = { var x = Both { try memcreate 4096, 1 }; var y = Both { try memcreate 4096, 1 }; let v = try map y.m; let r = if c then ref x else ref y; reset r; store v 0 (u32 1); }
fn x c bool = { var x = Both { try memcreate 4096, 1 }; var y = Both { try memcreate 4096, 1 }; let v = try map y.m; reset (pick x y c); store v 0 (u32 1); }
fn z = { var x = Both { try memcreate 4096, 1 }; var r = ref x; { var y = Both { try memcreate 4096, 1 }; r = pick x y false; }; r.n = 1; }
fn y1 c bool = { var xs = buffer Item; push xs Item { 1, 0 }; if c then { var ys = buffer Item; push ys Item { 1, 0 }; let r = pickv xs ys c; trim xs; r[0].w = 1; }; }
fn y2 c bool = { var x = Both { try memcreate 4096, 1 }; var y = Both { try memcreate 4096, 1 }; let r = if c then ref x else ref y; let v = try map r.m; setm x.m; store v 0 (u32 1); }
fn y3 c bool = { var x = Both { try memcreate 4096, 1 }; var y = Both { try memcreate 4096, 1 }; let v = try map (early x y c).m; setm x.m; store v 0 (u32 1); }
fn y4 = { var x = Item { 1, 0 }; var r = mk x x; { var y = Item { 2, 0 }; r = mk x y; }; r.b.w = 1; }
fn bk body (fn -> ref Both) = { reset (body ()); }
fn bkc = { var x = Both { try memcreate 4096, 1 }; let v = try map x.m; bk { ref x; }; store v 0 (u32 1); }
type Pick = enum Hit b ref Both | Miss
fn ym k Pick = { var x = Both { try memcreate 4096, 1 }; let v = try map (match k { Hit _ => ref x; Miss => ref x; }).m; drop x; store v 0 (u32 1); }
fn yn = { var x = Both { try memcreate 4096, 1 }; let v = try map (match (Hit { ref x }) { Hit q => q; Miss => panic "miss"; }).m; reset x; store v 0 (u32 1); }
type BB = rec a Both, b Both
fn yi c bool = { var x = BB { Both { try memcreate 4096, 1 }, Both { try memcreate 4096, 1 } }; let v = try map (if c then ref x.a else ref x.b).m; reset x.b; store v 0 (u32 1); }
fn yj c bool = { var x = BB { Both { try memcreate 4096, 1 }, Both { try memcreate 4096, 1 } }; let v = try map x.a.m; (if c then ref x.b else ref x.a).m = try memcreate 4096; store v 0 (u32 1); }
fn yk c bool = { var x = BB { Both { try memcreate 4096, 1 }, Both { try memcreate 4096, 1 } }; let v = try map (if c then ref x.a else ref x.a).m; reset x.b; store v 0 (u32 1); }
type Bag = rec items buffer 4 Item
global boths buffer Both
global bags arr 2 Bag
fn pickb p ref Bag, q ref Bag, c bool -> ref Bag = if c then p else q
fn gm c bool = { let r = pick boths[0] boths[1] c; r.m = try memcreate 4096; }
fn gi c bool = { let r = pickb bags[0] bags[1] c; r.items = buffer 4 Item; }
fn change p opt opt ref cap Memory = { assert p; assert p; p = try memcreate 4096 }
fn nested_local = {
    var m = try memcreate 4096
    let v = try map m
    let p = Some (Some (ref m))
    assert p
    assert p
    p = try memcreate 4096
    store v 0 (u32 1)
}
fn nested_call = {
    var m = try memcreate 4096
    let v = try map m
    change (Some (Some (ref m)))
    store v 0 (u32 1)
}
type Wrapped = rec items arr 1 opt opt ref cap Memory
fn nested_part = {
    var m = try memcreate 4096
    var box = Wrapped { }
    box.items[0] = Some (Some (ref m))
    change box.items[0]
}
