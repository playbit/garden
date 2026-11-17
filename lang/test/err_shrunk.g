-- expect: E022 f:4 Shrunk xs under r
-- expect: E022 g:3 Shrunk xs under r
-- expect: E022 h:3 Shrunk m under bytes
-- expect: E022 m:3 Shrunk xs under r
-- expect: E022 p:3 Shrunk m under bytes
-- expect: E022 u:3 Shrunk m under bytes
-- expect: E022 w:3 Shrunk o under bytes
-- expect: E022 x:3 Shrunk b.m under bytes
-- expect: E022 y:4 Shrunk r under bytes
-- expect: E022 z:2 Shrunk p under bytes
-- expect: E022 fr:4 Shrunk r.m under bytes
-- expect: E022 ma:3 Shrunk xs under r
-- expect: E022 mb:3 Shrunk xs under r
-- expect: E022 mc:4 Shrunk h under r
-- expect: E022 mc:4 Shrunk xs under h
-- expect: E022 mv:7 Shrunk b under w
-- expect: E022 mw:5 Shrunk b under h
-- expect: E022 mx:7 Shrunk b under h
-- expect: E022 tu:4 Shrunk xs under r
-- expect: E022 ij:5 Shrunk ys under s
-- expect: E022 im:4 Shrunk m2 under v
-- expect: E022 ib:5 Shrunk ys under s
-- expect: E021 iv:3 RootEscapes a temporary -> s
-- A growable value shrunk under a live reference (lang.md 2): trim
-- invalidates references into the value, as a scope's exit does, so a
-- reference rooted in it may not be live at the trim; dropping a Memory
-- capability likewise under a view mapped through it, and moving one,
-- since its next holder may drop it, and sv unmaps it where it leaves the
-- cell; a growable var given a whole new value is reset, so that is a
-- shrink too, and so is a var holding a Memory capability given a new
-- one, whole, inside an opt or in a record's field (u, w, x), since the one it held is dropped
-- there, and a whole new value written through a ref to one, a ref
-- binding's or a ref parameter's (y, z), or into its field (fr), where
-- the ref binding itself is no view (fs is fine). k is fine: the reference's block ended before the trim; q:
-- sendraw's gift goes as a clone, the giver's mapping kept; r: nothing is
-- rooted in a channel's handle, so its move is checked for nothing; and
-- s and t: a function's result leaves with every reference of the function
-- gone, alone or inside the value the function builds. A name a match
-- arm binds to a variant's reference is rooted where the reference is,
-- whether the scrutinee is a construction (ma) or a call's result (mb);
-- from a binding it is rooted in the binding, which the arm moves when it
-- takes a Memory capability too, so that is refused (mc). A value holding
-- references that moved holds them wherever it went, which the walk does
-- not follow, so what they may reach is not shrunk after: xs in mc's arm,
-- a record moved into one made before what it points into (mv), into a
-- call whose earlier argument is read out of it (mw), and into a call that
-- returned, a reference read out of it still live (mx). A reference among
-- a call's two results is rooted where the call's result is, as one alone
-- would be (tu). An if of two places is a place of either, wide, when it
-- is sliced (ij) or mapped (im), a branch written as a block too (ib): a
-- shrink of either is refused under what was made from it, and a new
-- value beside a place is a temporary, which a slice of the choice may
-- not outlive (iv); a branch that returns is no storage of the choice
-- (ir).
type Item = rec id int, w float;
fn f = { var xs = buffer Item; push xs Item { 1, 0 }; let r = ref xs[0]; trim xs; r.w = 2; };
fn g = { var xs = buffer Item; let r = push xs Item { 1, 0 }; trim xs; };
fn h = { let m = try memcreate 4096; let bytes = try map m; drop m; };
fn k = { var xs = buffer Item; { let r = push xs Item { 1, 0 }; r.w = 1; }; trim xs; };
fn m = { var xs = buffer Item; let r = push xs Item { 1, 0 }; xs = buffer Item; r.w = 2; };
fn p tx wchan cap Memory = { let m = try memcreate 4096; let bytes = try map m; try send tx m; };
fn q ch cap Channel = { let m = try memcreate 4096; let bytes = try map m; try sendraw ch bytes (Some m); };
fn r tx wchan int, text view byte -> wchan int = { let v = text; let other = tx; other; };
fn s -> cap Memory = { let m = try memcreate 4096; let bytes = try map m; store bytes 0 1; m; };
type Both = rec m cap Memory, n int;
fn t -> Both = { let m = try memcreate 4096; let bytes = try map m; store bytes 0 1; Both { m, 1 }; };
fn u = { var m = try memcreate 4096; let bytes = try map m; m = try memcreate 8192; };
fn w = { var o = memcreate 4096; let bytes = try map (try o); o = memcreate 8192; };
fn x = { var b = Both { try memcreate 4096, 1 }; let bytes = try map b.m; b.m = try memcreate 8192; };
fn y = { var m = try memcreate 4096; let r = ref m; let bytes = try map m; r = try memcreate 8192; store bytes 0 (u32 1); };
fn z p ref Both = { let bytes = try map p.m; p = Both { try memcreate 8192, 2 }; store bytes 0 (u32 1); };
fn fr = { var b = Both { try memcreate 4096, 1 }; let r = ref b; let bytes = try map b.m; r.m = try memcreate 8192; store bytes 0 (u32 1); };
fn fs = { var b = Both { try memcreate 4096, 1 }; let r = ref b; r.m = try memcreate 8192; };
type One = enum Has r ref Item | Nil;
fn has p ref Item -> One = Has { p };
fn ma = { var xs = buffer Item; push xs Item { 1, 0 }; match (Has { ref xs[0] }) { Has r => { trim xs; r.w = 1; }; Nil => {}; }; };
fn mb = { var xs = buffer Item; push xs Item { 1, 0 }; match has xs[0] { Has r => { trim xs; r.w = 1; }; Nil => {}; }; };
type Two = enum Carry r ref Item, m cap Memory | Zero;
fn mc = { var xs = buffer Item; push xs Item { 1, 0 }; let h = Carry { ref xs[0], try memcreate 4096 }; match h { Carry r m => { drop m; trim xs; r.w = 1; }; Zero => {}; }; };
type RH = rec r ref Item, c wchan int;
type K = rec x opt RH;
fn mv -> float = { var keep = K {}; var b = buffer Item; push b Item { 1, 0 }; let tx, rx = channel int; let w = RH { ref b[0], tx }; keep.x = Some w; trim b; if let k = keep.x then k.r.w else 0; };
fn use2 a ref Item, t RH, k int = {};
fn shr p ref buffer Item -> int = { trim p; 1; };
fn mw = { var b = buffer Item; push b Item { 1, 0 }; let tx, rx = channel int; let h = RH { ref b[0], tx }; use2 h.r h (shr b); };
fn take h RH = {};
fn mx -> float = { var b = buffer Item; push b Item { 1, 0 }; let tx, rx = channel int; let h = RH { ref b[0], tx }; let r = h.r; take h; b = buffer Item; r.w; };
fn pr x ref Item -> ref Item, int = x, 1;
fn tu = { var xs = buffer Item; push xs Item { 1, 0 }; let r, k = pr (ref xs[0]); trim xs; r.w = 2; };
fn ij c bool = { var xs = buffer Item; var ys = buffer Item; push ys Item { 1, 0 }; let s = (if c then xs else ys)[0..1]; trim ys; s[0].w = 2; };
fn im c bool = { var m1 = try memcreate 4096; var m2 = try memcreate 4096; let v = try map (if c then m1 else m2); m2 = try memcreate 4096; store v 0 (u32 1); };
fn mkv -> buffer Item = { var v = buffer Item; push v Item { 1, 0 }; v; };
fn ib c bool = { var xs = buffer Item; var ys = buffer Item; push ys Item { 1, 0 }; let s = (if c then xs else { ys; })[0..1]; trim ys; s[0].w = 2; };
fn iv c bool = { var xs = buffer Item; push xs Item { 1, 0 }; let s = (if c then xs else mkv ())[0..1]; s[0].w = 2; };
fn ir c bool, ys buffer Item -> int = { let s = (if c then ys else return 0)[0..1]; s.len; };
