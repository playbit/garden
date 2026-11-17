-- expect: E021 c:1 RootEscapes gxs -> p.r
-- expect: E021 a:2 RootEscapes gxs -> H.r
-- expect: E021 b:2 RootEscapes gxs -> gh.r
-- expect: E021 d:4 RootEscapes gxs -> r
-- expect: E021 e:3 RootEscapes gxs -> r
-- expect: E021 f:3 RootEscapes gxs joined with it
-- expect: E021 g:2 RootEscapes gxs -> the result of mk
-- expect: E021 q:2 RootEscapes gxs joined with a
-- expect: E021 r:2 RootEscapes gys joined with gxs
-- expect: E021 bk:2 RootEscapes gxs -> the block's result
-- expect: E021 g2:2 RootEscapes gxs -> the result of mk2
-- expect: E021 pj:2 RootEscapes gxs joined with gys
-- expect: E021 mj:1 RootEscapes gm joined with gm2
-- expect: E021 pb:2 RootEscapes gxs joined with gys
-- expect: E021 pt:1 RootEscapes gys joined with a temporary
-- expect: E021 pt:1 RootEscapes a temporary -> the result
-- expect: E022 pz:3 Shrunk gxs under s
-- expect: E021 gr:1 RootEscapes gxs -> gr
-- expect: E021 gv:1 RootEscapes gm -> gv
-- A reference into a global that can shrink is held only where a shrink
-- of the global sees it (lang.md 2, "Binding and references"): by a
-- reference binding, an argument or a result, never inside a value. A
-- field of a construction (a), another global (b), what a ref parameter
-- reaches (c), a var reference bound to another root (d) or to none (e),
-- a join with a reference into another root (f) and a value a function
-- builds from such an argument (g) are E021, and so are a global's
-- initializer that gives it one (gr, gv) and a function that may return
-- it or a reference rooted in a parameter (q) or in another global that
-- can shrink (r), whose result would keep one root, and a block whose
-- result is one, rooted in its parameter where it is called (bk); one
-- into a global that cannot shrink is clean (bf); a value a function
-- builds from one is refused among two results too (g2). An if or a
-- match of two places is a place of either where it is taken by address,
-- a growable value sliced (pj) or a Memory capability mapped (mj), a
-- branch written as a block (pb) and a new value beside the global (pt)
-- too, and is refused alike; a fixed-size value chosen by an if is a
-- copy (pc), and a branch that never yields joins nothing (pn), so the
-- choice is the global's, which a trim is refused under (pz). A reference binding of the
-- global, retargeted within it (h), a join with static data (k), a link
-- within the global's own elements (m) and a record of references into
-- a global that cannot shrink (n) are clean, and so is a trim of a
-- global under a record of references into a local (p), since no value
-- holds a reference into the global.
type Item = rec id int, w float;
type H = rec r ref Item;
type Node = rec key int, next opt link Node;
global gxs buffer Item;
global gys buffer Item;
global gns buffer Node;
global gfix arr 4 Item;
global gbytes buffer byte;
global gh H = H { ref gfix[0] };
global gm cap Memory = try memcreate 4096;
global gm2 cap Memory = try memcreate 4096;
global gr ref Item = first ();
global gv view byte = try map gm;
fn none -> opt ref Item = None;
fn first -> ref Item = { push gxs Item { 1, 0 }; ref gxs[0]; };
fn mk r ref Item -> H = H { r };
fn c p ref H = { p.r = ref gxs[0]; };
fn a = { push gxs Item { 1, 0 }; let h = H { ref gxs[0] }; trim gxs; h.r.w = 2; };
fn b = { push gxs Item { 1, 0 }; gh.r = ref gxs[0]; };
fn d = { var it = Item { 1, 0 }; var r = ref it; push gxs Item { 1, 0 }; r = ref gxs[0]; trim gxs; r.w = 2; };
fn e = { var r = none (); push gxs Item { 1, 0 }; r = Some (ref gxs[0]); trim gxs; if let x = r then x.w = 2; };
fn f c bool = { var it = Item { 1, 0 }; push gxs Item { 1, 0 }; let r = if c then ref gxs[0] else ref it; trim gxs; r.w = 2; };
fn g = { push gxs Item { 1, 0 }; let h = mk gxs[0]; trim gxs; h.r.w = 2; };
fn h = { push gxs Item { 1, 0 }; push gxs Item { 2, 0 }; var r = ref gxs[0]; r = ref gxs[1]; r.w = 2; };
fn k c bool = { push gbytes 1; let s = if c then gbytes[0..1] else "x"; print s; };
fn m = { push gns Node { 1, None }; let n = push gns Node { 2, None }; gns[0].next = n; };
fn n = { let h = H { ref gfix[0] }; h.r.w = 2; };
fn p = { var it = Item { 1, 0 }; let h = H { ref it }; trim gxs; h.r.w = 2; };
fn q c bool, a ref Item -> ref Item = { if c then return ref gxs[0]; a; };
fn r c bool -> ref Item = { if c then return ref gxs[0]; ref gys[0]; };
fn useb f (fn -> ref Item) = { let r = f (); trim gxs; r.w = 2; };
fn usef f (fn -> ref Item) -> float = { let r = f (); r.w; };
fn bk = { push gxs Item { 1, 0 }; useb { ref gxs[0]; }; };
fn bf -> float = usef { ref gfix[0]; };
fn mk2 r ref Item -> H, int = H { r }, 1;
fn g2 = { push gxs Item { 1, 0 }; let h, k = mk2 gxs[0]; };
fn pj c bool = { push gys Item { 1, 0 }; let s = (if c then gxs else gys)[0..1]; trim gys; s[0].w = 2; };
fn mj c bool = { let v = try map (if c then gm else gm2); gm2 = try memcreate 4096; store v 0 (u32 1); };
fn pc c bool -> int = { push gxs Item { 1, 0 }; push gys Item { 1, 0 }; if c then gxs[0].id else gys[0].id; };
fn mkv -> buffer Item = { var v = buffer Item; push v Item { 1, 0 }; v; };
fn pb c bool = { push gys Item { 1, 0 }; let s = (if c then gxs else { gys; })[0..1]; trim gys; s[0].w = 2; };
fn pt c bool -> view Item = (if c then gys else mkv ())[0..1];
fn usev s view Item = { print s.len; };
fn pn c bool = { push gxs Item { 1, 0 }; let s = (if c then gxs else panic "no")[0..1]; usev s; };
fn pz o opt int = { push gxs Item { 1, 0 }; let s = (match o { None => panic "x"; Some k => gxs; })[0..1]; trim gxs; usev s; };
