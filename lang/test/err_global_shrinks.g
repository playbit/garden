-- expect: E022 a:3 Shrunk gxs under r, by tg
-- expect: E022 b:3 Shrunk gxs under r, by rg
-- expect: E022 c:2 Shrunk gm under v, by mg
-- expect: E022 d:2 Shrunk gxs under argument 1, by tw
-- expect: E022 e:1 Shrunk gm under argument 1, by tv
-- expect: E022 f:2 Shrunk gxs under argument 1, by tt
-- expect: E022 g:3 Shrunk pxs under r, by tp
-- expect: E022 h:3 Shrunk gxs under r
-- expect: E022 k:2 Shrunk gxs in a block, which the function it is given to does not see
-- expect: E022 q:2 Shrunk gxs under a reference into it held elsewhere
-- expect: E022 s:2 Shrunk gxs under argument 1
-- expect: E022 t:2 Shrunk gbytes under a reference into it held elsewhere
-- expect: E022 u:2 Shrunk gxs under a reference into it held elsewhere
-- expect: E022 pv:2 Shrunk gbytes under a reference into it held elsewhere
-- expect: E022 x:3 Shrunk gxs under r, by tg
-- expect: E022 tq:2 Shrunk gxs under r, by tg
-- expect: E022 la:2 Shrunk gns under a reference into it held elsewhere
-- expect: E022 lg:2 Shrunk gpn under a reference into it held elsewhere
-- expect: E022 sq:3 Shrunk gqs under a reference into it held elsewhere
-- expect: E022 cs:2 Shrunk gpn under a reference into it held elsewhere
-- expect: E022 cl:2 Shrunk gn2 under a reference into it held elsewhere
-- expect: E022 dg:2 Shrunk gds under a reference into it held elsewhere
-- expect: E022 hw:2 Shrunk gw under a reference into it held elsewhere
-- expect: E022 hwc:2 Shrunk gw under a reference into it held elsewhere
-- A function that shrinks a global shrinks it at every call (lang.md 2,
-- "Binding and references"): a global lives for the program, so the
-- function that shrinks it cannot see a reference into it that its caller
-- holds. A trim (a), a whole new growable value (b) and a Memory
-- capability replaced (c), by a callee, under a reference of the
-- caller's; under the callee's own ref parameter, which the caller
-- pointed into the global (d, e), and through a second call (f); a
-- growable persistent root likewise (g), and a callee's shrink through a
-- ref parameter given the global (h). A block may not shrink a global,
-- since the function it is given to may hold a reference into it (k).
-- A value evaluated before the shrink in the same form holds the global
-- too: an earlier argument of the call a later argument shrinks it in
-- (q), another argument of the call that shrinks it through a ref (s), a
-- value printed before a later one (t), a whole buffer printed, which is
-- read in place (pv), the first of two results (u), and a
-- link an assignment's value takes before its place's call shrinks the
-- global (la), and a push of an element holding slices, built after its
-- slot, whose value shrinks the global (lg), and a send's channel read
-- from the global before a value that shrinks it (sq), and a string a
-- construction's field borrows from the global (cs) or a link it takes
-- into it (cl), read when the construction is stored, before a later
-- field that shrinks it, and a Display op's Display before its buffer's
-- number (dg), and a send's channel read from the global and written
-- anew in the value, there (hw) or by a call (hwc). A result
-- of a function that returns either a reference into the global or one
-- into a global that cannot shrink is rooted in the first (x), and one
-- among a call's two results in the global, its root (tq). The
-- reference taken
-- again after the call (m), a call that shrinks another global (n), one
-- that only grows it (p) and a trim of a global under a reference that
-- is either of two locals' (w) are clean, and so are a value copied out
-- of the global and printed (k1) or returned (k2) beside a later one
-- that shrinks it.
type Item = rec id int, w float
global gxs buffer Item
global gys buffer Item
global gm cap Memory = try memcreate 4096
global gbytes buffer byte
global gfix arr 4 Item
persist pxs buffer Item
fn tg = { trim gxs; }
fn rg = { gxs = buffer Item; }
fn mg = { gm = try memcreate 4096; }
fn tp = { trim pxs; }
fn ty = { trim gys; }
fn pg = { push gxs Item { 2, 0 }; }
fn tr xs ref buffer Item = { trim xs; }
fn tw r ref Item = { trim gxs; r.w = 2; }
fn tv v view byte = { gm = try memcreate 4096; store v 0 (u32 1); }
fn tt r ref Item = { tg (); r.w = 2; }
fn each n int, f (fn int -> bool) = { let r = ref gxs[0]; for i in 0..n { let _ = f i; }; r.w = 2; }
fn a = { push gxs Item { 1, 0 }; let r = ref gxs[0]; tg (); r.w = 2; }
fn b = { push gxs Item { 1, 0 }; let r = ref gxs[0]; rg (); r.w = 2; }
fn c = { let v = try map gm; mg (); store v 0 (u32 1); }
fn d = { push gxs Item { 1, 0 }; tw gxs[0]; }
fn e = { tv (try map gm); }
fn f = { push gxs Item { 1, 0 }; tt gxs[0]; }
fn g = { push pxs Item { 1, 0 }; let r = ref pxs[0]; tp (); r.w = 2; }
fn h = { push gxs Item { 1, 0 }; let r = ref gxs[0]; tr gxs; r.w = 2; }
fn k = { push gxs Item { 1, 0 }; each 3 { _ => trim gxs; true; }; }
fn m1 = { push gxs Item { 1, 0 }; tg (); push gxs Item { 1, 0 }; let r = ref gxs[0]; r.w = 2; }
fn n = { push gxs Item { 1, 0 }; let r = ref gxs[0]; ty (); r.w = 2; }
fn p = { push gxs Item { 1, 0 }; let r = ref gxs[0]; pg (); r.w = 2; }
fn useg r ref Item, x int = { r.w = 2; }
fn tgn -> int = { trim gxs; 1; }
fn tbn -> int = { trim gbytes; 1; }
fn tw2 r ref Item, xs ref buffer Item = { trim xs; r.w = 2; }
fn q = { push gxs Item { 1, 0 }; useg gxs[0] (tgn ()); }
fn s = { push gxs Item { 1, 0 }; tw2 gxs[0] gxs; }
fn t = { push gbytes 1; print gbytes[0..1] (tbn ()); }
fn u -> ref Item, int = { push gxs Item { 1, 0 }; ref gxs[0], tgn (); }
fn w c bool = { var xs = buffer Item; var ys = buffer Item; push xs Item { 1, 0 }; push ys Item { 1, 0 }; let r = if c then ref xs[0] else ref ys[0]; trim gxs; r.w = 2; }
fn pk c bool -> ref Item = { if c then return ref gxs[0]; ref gfix[0]; }
fn pv = { push gbytes 1; print gbytes " " (tbn ()) "\n"; }
fn x c bool = { push gxs Item { 1, 0 }; let r = pk c; tg (); r.w = 2; }
fn k1 = { push gxs Item { 1, 0 }; print gxs[0].id " " (tgn ()) "\n"; }
fn k2 -> Item, int = { push gxs Item { 1, 0 }; gxs[0], tgn (); }
fn gr2 -> ref Item, int = { push gxs Item { 1, 0 }; ref gxs[0], 1; }
fn tq = { let r, _ = gr2 (); tg (); r.w = 2; }
type Node = rec id int, next opt link Node
global gns buffer Node
fn shn -> int = { trim gns; push gns Node { 9, None }; 0; }
fn la = { push gns Node { 1, None }; gns[shn ()].next = Some (ref gns[0]); }
type Pn = rec name str, age int
global gpn buffer Pn
fn mkpn n int -> Pn = Pn { "x", n }
fn trpn -> int = { trim gpn; 6; }
fn lg = { push gpn Pn { "a", 1 }; push gpn (mkpn (trpn ())); }
type Qs = rec tx wchan int, n int
global gqs buffer Qs
fn trgq -> int = { trim gqs; 1; }
fn sq = { let w, _ = channel int 1; push gqs Qs { w, 0 }; let _ = send gqs[0].tx (trgq ()); }
fn cs = { push gpn Pn { "a name past fifteen bytes", 1 }; let _ = Pn { gpn[0].name, trpn () }; }
type Node2 = rec next opt link Node2, n int
global gn2 buffer Node2
fn shn2 -> int = { trim gn2; push gn2 Node2 { None, 9 }; 0; }
fn cl = { push gn2 Node2 { None, 1 }; push gn2 Node2 { Some (ref gn2[0]), shn2 () }; }
type Dg = rec d cap Display, n int
global gds buffer Dg
fn trgd -> int = { trim gds; 0; }
fn dg d cap Display = { push gds Dg { d, 0 }; let _ = std.display.map gds[0].d (trgd ()); }
type W1 = rec tx wchan int, n int
global gw buffer W1
fn setgw n wchan int -> int = { gw[0].tx = n; 5; }
fn hw l wchan int, l2 wchan int = { push gw W1 { l, 0 }; let _ = send gw[0].tx (if true then { gw[0].tx = l2; 5; } else 6); }
fn hwc l wchan int, l2 wchan int = { push gw W1 { l, 0 }; let _ = send gw[0].tx (setgw l2); }
