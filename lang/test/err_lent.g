-- expect: E021 keep:1 RootEscapes v -> h.v
-- expect: E021 point:1 RootEscapes x -> p.a
-- expect: E021 own:1 RootEscapes p -> p.v
-- expect: E021 deep:1 RootEscapes p -> p.a.v
-- expect: E021 swap:2 RootEscapes p -> p[].a
-- expect: E021 swap:3 RootEscapes p -> p[].a
-- expect: E021 retarget:3 RootEscapes p -> p.q
-- expect: E021 through:1 RootEscapes x -> h.inner.r
-- expect: E021 each2:1 RootEscapes rs -> p.r
-- expect: E021 each3:1 RootEscapes rs -> p.r
-- expect: E021 viablock:2 RootEscapes x -> q.r
-- expect: E021 blockparams:1 RootEscapes v -> h.v
-- expect: E022 a:5 Shrunk m under a reference into it held elsewhere
-- expect: E021 b:6 RootEscapes xs -> r
-- expect: E022 c:2 Shrunk m under a reference into it held elsewhere
-- expect: E022 d:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 e:3 Shrunk xs under argument 1
-- expect: E022 f:8 Shrunk xs under a reference into it held elsewhere
-- expect: E022 g:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 h:4 Shrunk s.items under a reference into it held elsewhere
-- expect: E021 j:6 RootEscapes m -> r.v
-- expect: E022 o:4 Shrunk u.x.items under a reference into it held elsewhere
-- expect: E022 q:9 Shrunk ys under a reference into it held elsewhere
-- expect: E022 t:5 Shrunk ys under a reference into it held elsewhere
-- expect: E023 u:6 Link the value may be in another root than xs[].next
-- expect: E022 la:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 lp:4 Shrunk xs under a reference into it held elsewhere
-- expect: E022 lh:3 Shrunk ps under a reference into it held elsewhere
-- expect: E022 lq:3 Shrunk ps under a reference into it held elsewhere
-- expect: E022 lc:3 Shrunk ps under a reference into it held elsewhere
-- expect: E022 ln:3 Shrunk ps under a reference into it held elsewhere
-- expect: E022 lv:7 Shrunk as under a reference into it held elsewhere
-- expect: E022 lvb:7 Shrunk bs while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E022 ls:4 Shrunk qs under a reference into it held elsewhere
-- expect: E022 lsel:4 Shrunk qs under a reference into it held elsewhere
-- expect: E022 lraw:6 Shrunk rqs under a reference into it held elsewhere
-- expect: E027 lmv:2 Moved w, which its form uses as a channel after this
-- expect: E022 lmw:4 Shrunk b while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E027 lmw:4 Moved b while its form uses a channel from a place that may be one of several, which holds every binding as long-lived
-- expect: E022 lselw:4 Shrunk b while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E027 lselw:4 Moved b while its form uses a channel from a place that may be one of several, which holds every binding as long-lived
-- expect: E022 lpw:4 Shrunk qs while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E022 lhw:5 Shrunk qs while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E027 lax:3 Moved x assigned over, which drops the handle its form uses as a channel after this
-- expect: E027 laxw:4 Moved b.tx assigned over while its form uses a channel from a place that may be one of several, which holds every binding as long-lived
-- expect: E027 laxp:4 Moved p assigned over, which drops the handle its form uses as a channel after this
-- expect: E027 laxs:3 Moved a.u assigned over, in a, whose channel its form uses after this
-- expect: E027 laxv:5 Moved the value.tx assigned over, a place that may be one of several, while its form uses a channel that may be in x after this
-- expect: E027 laxq:4 Moved p assigned over, in a, whose channel its form uses after this
-- A reference that went where no binding shows it holds its root
-- (lang.md 2, "Binding and references"): a store into the storage of a
-- binding made before the root (a), into its own root's, a field of it
-- (h) or a part of that field (o), and inside a block argument (f), each
-- until the root's scope ends; an argument of a call, until the call
-- returns: a later argument that moves the handle (c) or whose call
-- shrinks the root (d), the call's own shrink of another argument (e),
-- and a block argument's, which runs once every argument is evaluated
-- (g). The call's hold ends at its return (k), and a construction's
-- while it is built, the value holding the root wherever it goes (l, n).
-- A reference that may reach either of two roots holds both, stored (q)
-- or as an argument (t), and is stored into by no reference (j). So a
-- function stores into what a parameter reaches no reference rooted in a
-- parameter, another's (keep, point) or its own, made from a part of it
-- (own, deep, retarget) or copied within it (swap), which the caller
-- would not see; a link it may store (link), the way to point within a
-- pool. The caller's storage is also what a reference held in a value
-- parameter reaches (through) or an element a for binds of one
-- (each2), of a match's too (each3), what a block's call returns (viablock)
-- and a block's parameters (blockparams). A reference that may reach
-- either of two roots is no link (u). A var reference is retargeted
-- within its root alone (b). An assignment's value, and a push's, holds
-- what it points into while the place, or the buffer pushed onto, is
-- evaluated, which is after the value (la, lp). An element holding
-- slices is built where it lies, after its place or slot, and its value
-- may not shrink the buffer (lh, lq), a construction's fields too (lc).
-- A string a construction's field borrows holds what it lies in until
-- the construction is built, which copies its bytes (ln).
-- A string that may be either of two holds both while the place runs
-- (lv), the one the walk does not keep too (lvb), and nothing after,
-- since it was copied (lw). A send's channel,
-- read before its value, holds what it was read from (ls), a select's
-- send case's (lsel) and sendraw's (lraw) too, and its binding may not
-- be moved in the value (lmv); read from a place that may be either of
-- two, every binding as long-lived, since the walk keeps one of the two
-- (lmw, lselw). A buffer that may be either of two holds every binding
-- as long-lived while an element holding slices is built in it, pushed
-- (lpw) or assigned (lhw); and nothing after its form (lmk). An
-- assignment over the channel's handle in the value drops it, and is
-- refused as a move is (lax), into any binding a wide place may be
-- (laxw), through a reference into it (laxp), over another part of its
-- binding (laxs), through a reference to one (laxq) or through a place
-- that may be one of several (laxv); one over a part without a handle,
-- or after the send, is not (lak), nor a reference field retargeted
-- (laxr).
type Item = rec id int, w float;
type H = rec v view byte;
type M = rec v opt view byte, m cap Memory;
type Pair = rec a ref Item;
type R = rec r ref Item;
type S = rec r opt ref Item, items buffer Item;
type U = rec k int, x S;
type V = rec v view byte, m cap Memory;
type W = rec a V, k int;
type Node = rec id int, next opt link Node;
type S3 = rec r ref Item, q ref Item, items buffer Item;
fn take2 x view byte, m cap Memory -> u32 = { drop m; load u32 x 0; };
fn use2 a ref Item, k u32 -> u32 = k;
fn usep p Pair -> float = p.a.w;
fn shrunk p ref buffer Item -> u32 = { trim p; u32 1; };
fn twice a ref Item, p ref buffer Item = { trim p; a.w = 1; };
fn first f (fn -> bool), r ref Item = { let k = f (); r.w = 1; };
fn each p ref buffer Item, f (fn ref Item -> bool) = { let k = f (ref p[0]); };
fn keep h ref H, v view byte = { h.v = v; };
fn point p ref Pair, x ref Item = { p.a = x; };
fn own p ref M = { p.v = Some (try map p.m); };
fn deep p ref W = { p.a.v = try map p.a.m; };
fn link p ref buffer Node, k int = { p[k].next = Some (ref p[0]); };
fn swap p ref buffer Pair = { let t = p[0].a; p[0].a = p[1].a; p[1].a = t; };
fn retarget p ref S3 = { var q = p.r; q = ref p.items[0]; p.q = q; };
type RR = rec inner ref R;
fn through h RR, x ref Item = { h.inner.r = x; };
fn each2 p ref R, rs view opt ref Item = { for x in rs { if let q = x then p.r = q; }; };
type Way = enum Ahead | Aback;
fn each3 p ref R, k Way, rs view opt ref Item = { for x in (match k { Ahead => rs; Aback => rs; }) { if let q = x then p.r = q; }; };
fn viablock h ref R, x ref Item, f (fn ref R -> ref R) = { let q = f h; q.r = x; };
fn callsvia = { var zs = buffer Item; push zs Item { 0, 0 }; var r = R { ref zs[0] }; var r2 = R { ref zs[0] }; var xs = buffer Item; push xs Item { 1, 0 }; viablock r xs[0] { p => ref r2; }; };
fn run f (fn ref H, view byte -> bool) -> u32 = { let m = try memcreate 4096; var h = H { try map m }; let m2 = try memcreate 4096; let k = f h (try map m2); drop m2; load u32 h.v 0; };
fn blockparams -> u32 = run { h v => h.v = v; true; };
fn a = { let m0 = try memcreate 4096; var h = H { try map m0 }; let m = try memcreate 4096; h.v = try map m; drop m; let x = load u32 h.v 0; };
fn b = { var ys = buffer Item; push ys Item { 1, 0 }; var r = ref ys[0]; var xs = buffer Item; push xs Item { 2, 0 }; r = ref xs[0]; trim xs; r.w = 2; };
fn c = { let m = try memcreate 4096; let x = take2 (try map m) m; };
fn d = { var xs = buffer Item; push xs Item { 1, 0 }; let k = use2 xs[0] (shrunk xs); };
fn e = { var xs = buffer Item; push xs Item { 1, 0 }; twice xs[0] xs; };
fn f = { var ys = buffer Item; push ys Item { 3, 0 }; var h = R { ref ys[0] }; var xs = buffer Item; push xs Item { 1, 0 }; push xs Item { 2, 0 }; each xs { x => h.r = ref xs[1]; true; }; trim xs; h.r.w = 2; };
fn g = { var xs = buffer Item; push xs Item { 1, 0 }; first { trim xs; true; } xs[0]; };
fn h = { var s = S { None, buffer Item }; push s.items Item { 1, 0 }; s.r = Some (ref s.items[0]); trim s.items; };
fn j c bool = { let m0 = try memcreate 4096; var h1 = H { try map m0 }; var h2 = H { try map m0 }; let m = try memcreate 4096; let r = if c then ref h1 else ref h2; r.v = try map m; };
fn k = { var xs = buffer Item; push xs Item { 1, 0 }; let x = use2 xs[0] 1; trim xs; };
fn l = { var xs = buffer Item; push xs Item { 1, 0 }; let s = usep Pair { ref xs[0] }; trim xs; };
fn n = { var xs = buffer Item; push xs Item { 1, 0 }; if xs.len > 0 then { let p = Pair { ref xs[0] }; let s = usep p; }; trim xs; };
fn o = { var u = U { 1, S { None, buffer Item } }; push u.x.items Item { 1, 0 }; u.x.r = Some (ref u.x.items[0]); trim u.x.items; };
fn q c bool = { var zs = buffer Item; push zs Item { 0, 0 }; var h = R { ref zs[0] }; var xs = buffer Item; push xs Item { 1, 0 }; var ys = buffer Item; push ys Item { 2, 0 }; h.r = if c then ref xs[0] else ref ys[0]; trim ys; };
fn t c bool = { var xs = buffer Item; push xs Item { 1, 0 }; var ys = buffer Item; push ys Item { 2, 0 }; let k = use2 (if c then ref xs[0] else ref ys[0]) (shrunk ys); };
fn u c bool = { var xs = buffer Node; push xs Node { 2, None }; push xs Node { 3, None }; var ys = buffer Node; push ys Node { 1, None }; xs[1].next = if c then Some (ref xs[0]) else Some (ref ys[0]); };
fn shrunkn p ref buffer Node -> int = { trim p; push p Node { 9, None }; 0; };
fn pickn p ref buffer Node -> ref buffer Node = { trim p; push p Node { 9, None }; p; };
fn la = { var xs = buffer Node; push xs Node { 1, None }; xs[shrunkn xs].next = Some (ref xs[0]); };
fn lp = { var xs = buffer Node; push xs Node { 1, None }; push xs Node { 2, None }; push (pickn xs) Node { 3, Some (ref xs[1]) }; };
type Pn = rec name str, age int;
fn mkp n int -> Pn = Pn { "x", n };
fn trp xs ref buffer Pn -> int = { trim xs; 5; };
fn lh = { var ps = buffer Pn; push ps Pn { "a", 1 }; ps[0] = mkp (trp ps); };
fn lq = { var ps = buffer Pn; push ps Pn { "a", 1 }; push ps (mkp (trp ps)); };
fn lc = { var ps = buffer Pn; push ps Pn { "a", 1 }; push ps Pn { "x", trp ps }; };
fn ln = { var ps = buffer Pn; push ps Pn { "a name past fifteen bytes", 1 }; let p = Pn { ps[0].name, trp ps }; };
fn trs xs ref buffer str -> int = { trim xs; 0; };
fn lv c bool = { var as = buffer str; var bs = buffer str; push as "alpha"; push bs "b"; var hs = buffer Pn; push hs Pn { "x", 1 }; hs[trs as].name = if c then as[0] else bs[0]; };
fn lvb c bool = { var as = buffer str; var bs = buffer str; push as "alpha"; push bs "b"; var hs = buffer Pn; push hs Pn { "x", 1 }; hs[trs bs].name = if c then as[0] else bs[0]; };
fn lw c bool = { var as = buffer str; var bs = buffer str; push as "alpha"; push bs "b"; var ss = buffer str; push ss (if c then as[0] else bs[0]); trim as; };
type Qs = rec tx wchan int, n int;
fn trq xs ref buffer Qs -> int = { trim xs; 1; };
fn ls = { var qs = buffer Qs; let w, r = channel int 1; push qs Qs { w, 0 }; let ok = send qs[0].tx (trq qs); };
type Msgb = arr byte;
type RQs = rec o wchan Msgb, n int;
fn trrq xs ref buffer RQs -> opt cap Memory = { trim xs; None; };
fn consumew w wchan int -> int = { drop w; 7; };
fn lsel = { var qs = buffer Qs; let w, r = channel int 1; push qs Qs { w, 0 }; select { send qs[0].tx (trq qs) => { }; default => { }; }; };
fn lraw = { var rqs = buffer RQs; let out, inbox = endpoint Msgb; push rqs RQs { out, 0 }; var bs = buffer byte; push bs 1; let ok = sendraw rqs[0].o bs[0..1] (trrq rqs); };
fn lmv = { let w, r = channel int 1; let ok = send w (consumew w); };
type Wm = rec tx wchan int, m cap Memory;
fn sinkm x Wm -> int = 1;
fn lmw c bool = { let w, r = channel int 1; let a = Wm { clone w, try memcreate 4096 }; let b = Wm { clone w, try memcreate 4096 }; let ok = send (if c then a else b).tx (sinkm b); };
fn lselw c bool = { let w, r = channel int 1; let a = Wm { clone w, try memcreate 4096 }; let b = Wm { clone w, try memcreate 4096 }; select { send (if c then a else b).tx (sinkm b) => { }; default => { }; }; };
fn lpw c bool = { var ps = buffer Pn; var qs = buffer Pn; push qs Pn { "a", 1 }; push (if c then ref ps else ref qs) (mkp (trp qs)); };
fn lhw c bool = { var ps = buffer Pn; var qs = buffer Pn; push ps Pn { "a", 1 }; push qs Pn { "a", 1 }; (if c then ref ps else ref qs)[0] = mkp (trp qs); };
fn lmk c bool = { let w, r = channel int 1; let a = Wm { clone w, try memcreate 4096 }; let b = Wm { clone w, try memcreate 4096 }; let ok = send (if c then a else b).tx 1; let n = sinkm b; };
fn lax c bool = { let w, r = channel int 1; var x = clone w; let ok = send x (if c then { x = clone w; 1; } else 0); };
fn laxw c bool = { let w, r = channel int 1; var a = Wm { clone w, try memcreate 4096 }; var b = Wm { clone w, try memcreate 4096 }; let ok = send (if c then a else b).tx (if c then 0 else { b.tx = clone w; 1; }); };
fn lak c bool = { let w, r = channel int 1; var a = Qs { clone w, 0 }; let ok = send a.tx (if c then { a.n = 5; 1; } else 0); a.tx = clone w; };
fn laxp c bool = { let w, r = channel int 1; var x = clone w; let p = ref x; let ok = send x (if c then { p = clone w; 1; } else 0); };
type Qu = rec tx wchan int, u wchan int;
fn laxs c bool = { let w, r = channel int 1; var a = Qu { clone w, clone w }; let ok = send a.tx (if c then { a.u = clone w; 1; } else 0); };
fn laxv c bool = { let w, r = channel int 1; var a = Qs { clone w, 0 }; var b = Qs { clone w, 0 }; var x = clone w; let ok = send x (if c then 0 else { (if c then ref a else ref b).tx = clone w; 1; }); };
fn laxq c bool = { let w, r = channel int 1; var a = Qu { clone w, clone w }; let p = ref a.u; let ok = send a.tx (if c then { p = clone w; 1; } else 0); };
type Hr = rec tx wchan int, r ref Qs;
fn laxr c bool = { let w, r = channel int 1; var a = Qs { clone w, 0 }; var b = Qs { clone w, 0 }; var h = Hr { clone w, ref a }; let ok = send h.tx (if c then { h.r = ref b; 1; } else 0); };
