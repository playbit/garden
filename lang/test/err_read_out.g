-- A reference read out of a value is rooted in the value, which bounds
-- how long it lives, and reaches what the value's references reach, which
-- the walk does not know (lang.md 2, "Binding and references"). Nothing
-- is shrunk through it: a whole value written through it (a), a call that
-- shrinks through a ref (b), a callee's shrink through one read out of
-- what its ref parameter reaches (c) or out of its value parameter (d), a
-- function's result that returns one (e), an if let's (f), a match arm's
-- (g), a ref of one (h), a trim through one (k) or through an element a
-- for binds (l). No reference rooted in a binding is stored through one,
-- a local value's (m), a copy of a value parameter's (n), the same in a
-- block (o), pushed (pu) or into a slice of what it reaches (q); and a
-- var reference is not retargeted to one (s). A view mapped from a
-- capability one reaches is rooted where the value is, a temporary for
-- one not bound (mp); and nothing is shrunk through one read out of a
-- value not bound, a construction (nb) or a match's (nm).
-- Values read and written through one are fine (t), as is a reference
-- field of a local value assigned anew (u), and a view mapped through one
-- a match reads out of a bound value, rooted in that value (mq); a link read out of a pool is
-- none of these, since its target lies in the pool (tree.g's cursor).
-- expect: E022 a:5 Shrunk r is read out of h
-- expect: E022 b:4 Shrunk h.b is read out of h
-- expect: E022 c:1 Shrunk p.b is read out of p
-- expect: E022 d:1 Shrunk q.b is read out of q
-- expect: E022 e:4 Shrunk the value is read out of h
-- expect: E022 f:3 Shrunk q is read out of h
-- expect: E022 g:3 Shrunk q is read out of e
-- expect: E022 h:3 Shrunk w.b is read out of w
-- expect: E022 k:4 Shrunk w.v is read out of w
-- expect: E022 l:5 Shrunk q is read out of w
-- expect: E021 m:2 RootEscapes x -> w.inner.r
-- expect: E021 n:2 RootEscapes x -> c.inner.r
-- expect: E021 o:1 RootEscapes x -> c.inner.r
-- expect: E021 pu:3 RootEscapes x -> w.v
-- expect: E021 q:9 RootEscapes ys -> s[].r
-- expect: E021 s:4 RootEscapes w -> r
-- expect: E021 mp:2 RootEscapes a temporary -> v
-- expect: E022 nb:3 Shrunk the value.b is read out of a temporary
-- expect: E022 nm:4 Shrunk the value.b is read out of a temporary
type Item = rec id int, w float;
type Both = rec m cap Memory, n int;
type RB = rec b ref Both;
type R = rec r ref Item;
type RR = rec inner ref R;
type V = rec v ref buffer Item;
type VR = rec v ref buffer R;
type O = rec o opt ref Both;
type E = enum One b ref Both | Zero;
type RB2 = rec b ref Both, own Both;
type RS = rec rs buffer opt ref buffer Item;
fn reset p ref Both = { p = Both { try memcreate 4096, 2 }; };
fn tr p ref buffer Item = { trim p; };
fn get p ref RB -> ref Both = p.b;
fn a = { var x = Both { try memcreate 4096, 1 }; let v = try map x.m; let h = RB { ref x }; var r = h.b; r = Both { try memcreate 4096, 2 }; store v 0 (u32 1); };
fn b = { var x = Both { try memcreate 4096, 1 }; let v = try map x.m; let h = RB { ref x }; reset h.b; store v 0 (u32 1); };
fn c p ref RB = { reset p.b; };
fn d q RB = { reset q.b; };
fn e = { var x = Both { try memcreate 4096, 1 }; let v = try map x.m; var h = RB { ref x }; reset (get h); store v 0 (u32 1); };
fn f = { var x = Both { try memcreate 4096, 1 }; let h = O { Some (ref x) }; if let q = h.o then reset q; };
fn g = { var x = Both { try memcreate 4096, 1 }; let e = One { ref x }; match e { One q => reset q; Zero => {}; }; };
fn h = { var x = Both { try memcreate 4096, 1 }; let w = RB { ref x }; reset (ref w.b); };
fn k = { var xs = buffer Item; push xs Item { 1, 0 }; let w = V { ref xs }; tr w.v; };
fn l = { var xs = buffer Item; var w = RS {}; push w.rs None; w.rs[0] = Some (ref xs); for r in w.rs { if let q = r then trim q; }; };
fn m p ref R, x ref Item = { let w = RR { p }; w.inner.r = x; };
fn n p RR, x ref Item = { var c = p; c.inner.r = x; };
fn o p RR, x ref Item = { { var c = p; c.inner.r = x; }; };
fn pu x ref Item = { var rs = buffer R; let w = VR { ref rs }; push w.v R { x }; };
fn q = { var rs = buffer R; var zs = buffer Item; push zs Item { 0, 0 }; push rs R { ref zs[0] }; let w = VR { ref rs }; var ys = buffer Item; push ys Item { 1, 0 }; let s = w.v[0..1]; s[0].r = ref ys[0]; };
fn s = { var x = Both { try memcreate 4096, 1 }; var w = RB2 { ref x, Both { try memcreate 4096, 3 } }; var r = ref w.own; r = w.b; };
fn mp = { var x = Both { try memcreate 4096, 1 }; let v = try map (RB { ref x }).b.m; reset (ref x); store v 0 (u32 1); };
fn t = { var x = Both { try memcreate 4096, 1 }; var w = RB2 { ref x, Both { try memcreate 4096, 3 } }; w.b.n = 5; let k = w.b.n; reset w.own; };
fn u = { var zs = buffer Item; push zs Item { 0, 0 }; var w = R { ref zs[0] }; var ys = buffer Item; push ys Item { 1, 0 }; w.r = ref ys[0]; w.r.w = 2; };
fn mq = { var x = Both { try memcreate 4096, 1 }; let e = One { ref x }; let v = try map (match e { One q => q; Zero => panic "z"; }).m; store v 0 (u32 1); };
fn nb = { var x = Both { try memcreate 4096, 1 }; let v = try map x.m; reset (RB { ref x }).b; store v 0 (u32 1); };
fn nm k E = { var x = Both { try memcreate 4096, 1 }; let h = RB { ref x }; let v = try map x.m; reset (match k { One q => h; Zero => h; }).b; store v 0 (u32 1); };
fn main = {};
