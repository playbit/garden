-- expect: E022 pb:2 Shrunk bs under a reference into it held elsewhere
-- expect: E022 pv:2 Shrunk bs under a reference into it held elsewhere
-- expect: E022 ps:3 Shrunk hs under a reference into it held elsewhere
-- expect: E022 mr:1 Shrunk p under a reference into it held elsewhere
-- expect: E022 mrh:1 Shrunk p under a reference into it held elsewhere
-- expect: E022 mrl:1 Shrunk q under a reference into it held elsewhere
-- expect: E022 mrg:1 Shrunk gxs under a reference into it held elsewhere
-- expect: E022 fv:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 fc:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 fw:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 fg:2 Shrunk gxs under a reference into it held elsewhere
-- expect: E022 fgc:2 Shrunk gxs under a reference into it held elsewhere
-- expect: E022 ff:3 Shrunk b.items under a reference into it held elsewhere
-- expect: E022 fr:4 Shrunk xs under a reference into it held elsewhere
-- expect: E022 fs:3 Shrunk hs under a reference into it held elsewhere
-- expect: E022 fi:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 fb:2 Shrunk bs under a reference into it held elsewhere
-- expect: E022 fa:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 ft:3 Shrunk xs under a reference into it held elsewhere
-- expect: E022 fq:1 Shrunk gxs under a reference into it held elsewhere across a suspension point
-- expect: E022 fl:4 Shrunk xs under v
-- expect: E022 fx:2 Shrunk b under a reference into it held elsewhere
-- expect: E022 pa:3 Shrunk rs under a reference into it held elsewhere
-- expect: E022 pg:2 Shrunk grs under a reference into it held elsewhere
-- expect: E022 pq:2 Shrunk grs under a reference into it held elsewhere across a suspension point
-- expect: E022 pr:3 Shrunk rs under a reference into it held elsewhere
-- expect: E022 fp:3 Shrunk rs under a reference into it held elsewhere
-- expect: E022 pi:4 Shrunk rs under a reference into it held elsewhere
-- expect: E022 py:3 Shrunk rs under a reference into it held elsewhere
-- expect: E022 fy:3 Shrunk rs under a reference into it held elsewhere
-- expect: E022 pe:5 Shrunk cs under a reference into it held elsewhere
-- expect: E022 pw:5 Shrunk rb under a reference into it held elsewhere
-- expect: E022 pwc:5 Shrunk rb while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E022 fwc:5 Shrunk rb while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E022 pb2:5 Shrunk b1 under a reference into it held elsewhere
-- expect: E022 fb2:5 Shrunk b1.rs under a reference into it held elsewhere
-- expect: E022 pt:3 Shrunk rs while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E022 ft2:3 Shrunk rs while its form uses a value or a place that may be one of several, which holds every binding as long-lived
-- expect: E022 pbn:3 Shrunk rs under a reference into it held elsewhere
-- expect: E022 fbn:3 Shrunk rs under a reference into it held elsewhere
-- A value taken in place early in a form holds its root while a later
-- part of the form is evaluated (lang.md 2, "Binding and references"),
-- a local's as a global's: a buffer printed, which is read in place
-- (pb), a view (pv) or a slice read out of an element (ps) printed before
-- a later argument trims what it lies in, and an arr n byte, which print
-- reads as a str where it lies, a local's (pa) or a global's, before a
-- call that trims it (pg) or a suspension point (pq), or one read
-- through a reference a call or an if gives (pr, fp, pi), or a copy of a
-- fixed-size value, read where its referent lies (py, fy), or an arr
-- under a choice the emitter takes by address, of records that grow
-- (pb2, fb2), or read through a reference out of a call's value, which
-- holds every binding it may reach (pt, ft2), and a buffer n T in an
-- element (pbn, fbn); a value that may lie in either of two buffers
-- holds both, printed (pe, pw, pwc) or walked (fwc); the first of two
-- results (mr), a record holding a view (mrh) and a place given as a
-- reference result (mrl), a global's too (mrg). The bytes of a load, a
-- store and a sendraw hold nothing, since they are evaluated after the
-- rest of the form (build_order.g). A for over a view walks it where it
-- is, its length its own, so what the view lies in may not shrink while
-- the body runs: a trim (fv), a call that trims (fc), a whole new value
-- (fw), a global's trim and a call that trims it (fg, fgc), a field's
-- (ff), a view a function returns (fr), a slice read out of an element
-- (fs), a trim in a nested loop (fi), a buffer of bytes (fb), an arr in a
-- buffer's element (fa), a view read out of a new value (ft), and a
-- suspension point while the view is a global's (fq). A view bound
-- before the loop is named (fl). An arr in a growable record's fixed part
-- holds the record too, though a whole new value of it leaves the arr
-- where it is (fx). A for over a buffer, which ends at the first element
-- a trim took (kb, kh), a trim of another buffer (ko) or after the loop
-- (ka), an element printed, which is copied (ke), a store before a trim
-- (ks), a local arr written in its own loop (kl), a local buffer n T
-- trimmed in its own, whole or a record's field (kbn, kbr), a for over a global buffer with a suspension
-- point (kq), an arr printed before a call that writes it, which is no
-- shrink (kw), an arr an if copies out, printed (kc) or walked (kf) while
-- what it was copied from is trimmed, a field of a record a call gives by
-- value (kv), a copy bound before the trim (ky, kx), and a copy of
-- either of two given to a call, beside a later trim of a third buffer
-- (kcw), and a view of either of two buffers walked or printed beside a
-- trim of a third (kwf, kwp), are clean.
type Item = rec id int, w float
type Named = rec name str, id int
type Box = rec a arr 4 int, items buffer Item
type R = rec a arr 4 int
type H = rec v view Item
type RA = rec a arr 4 byte, n int
global gxs buffer Item
global grs buffer RA
fn tb p ref buffer byte -> int = { trim p; 0; }
fn ti p ref buffer Item -> int = { trim p; 0; }
fn tn p ref buffer Named -> int = { trim p; 0; }
fn tg -> int = { trim gxs; 0; }
fn first2 p ref buffer Item -> view Item = p[0..2]
fn mkh p ref buffer Item -> H = H { v = p[0..1] }
fn mkbs -> buffer byte = { var bs = buffer byte; push bs (byte 1); push bs (byte 2); push bs (byte 3); push bs (byte 4); bs; }
fn pb = { var bs = mkbs (); print bs " " (tb bs) "\n"; }
fn pv = { var bs = mkbs (); print bs[0..2] " " (tb bs) "\n"; }
fn ps = { var hs = buffer Named; push hs Named { "a", 1 }; print hs[0].name " " (tn hs) "\n"; }
fn mr p ref buffer Item -> view Item, int = p[0..1], ti p
fn mkhv p ref buffer Item -> H = H { v = p[0..1] }
fn mrh p ref buffer Item -> H, int = mkhv p, ti p
fn trra p ref buffer RA -> int = { trim p; 0; }
fn mrl q ref buffer RA -> str, int = q[0].a, trra q
fn mrg -> view Item, int = gxs, tg ()
fn fv = { var xs = buffer Item; push xs Item { 1, 0 }; for _ in xs[0..1] { trim xs; }; }
fn fc = { var xs = buffer Item; push xs Item { 1, 0 }; for _ in xs[0..1] { ti xs; }; }
fn fw = { var xs = buffer Item; push xs Item { 1, 0 }; for _ in xs[0..1] { xs = buffer Item; }; }
fn fg = { push gxs Item { 1, 0 }; for _ in gxs[0..1] { trim gxs; }; }
fn fgc = { push gxs Item { 1, 0 }; for _ in gxs[0..1] { tg (); }; }
fn ff = { var b = Box {}; push b.items Item { 1, 0 }; for _ in b.items[0..1] { trim b.items; }; }
fn fr = { var xs = buffer Item; push xs Item { 1, 0 }; push xs Item { 2, 0 }; for _ in first2 xs { trim xs; }; }
fn fs = { var hs = buffer Named; push hs Named { "a", 1 }; for _ in hs[0].name { trim hs; }; }
fn fi = { var xs = buffer Item; push xs Item { 1, 0 }; for _ in xs[0..1] { for _ in 0..2 { trim xs; }; }; }
fn fb = { var bs = mkbs (); for _ in bs[0..4] { trim bs; }; }
fn fa = { var xs = buffer R; push xs R {}; for x in xs[0].a { trim xs; print x "\n"; }; }
fn ft = { var xs = buffer Item; push xs Item { 1, 0 }; for _ in (mkh xs).v { trim xs; }; }
fn fq rx rchan int = { for _ in gxs[0..1] { let _ = try recv rx; }; }
fn fl = { var xs = buffer Item; push xs Item { 1, 0 }; let v = xs[0..1]; for _ in v { trim xs; }; }
fn fx = { var b = Box {}; for _ in b.a { b = Box {}; }; }
fn kb = { var xs = buffer Item; push xs Item { 1, 0 }; for _ in xs { trim xs; }; }
fn kh = { var hs = buffer Named; push hs Named { "a", 1 }; for h in hs { trim hs; print h.name "\n"; }; }
fn ko = { var xs = buffer Item; var ys = buffer Item; push xs Item { 1, 0 }; for _ in xs[0..1] { trim ys; }; }
fn ka = { var xs = buffer Item; push xs Item { 1, 0 }; for x in xs[0..1] { print x.id "\n"; }; trim xs; }
fn ke = { var bs = mkbs (); print bs[0] " " (tb bs) "\n"; }
fn ks = { var bs = mkbs (); store bs[0..4] 0 (byte 7); trim bs; }
fn kl = { var a = arr 4 int; for _ in a { a = arr 4 int; }; }
fn kq rx rchan int = { for _ in gxs { let _ = try recv rx; }; }
fn tra p ref buffer RA -> int = { trim p; 0; }
fn tgr -> int = { trim grs; 0; }
fn zap a ref arr 4 byte -> int = { a[0] = byte 9; 0; }
fn pa = { var rs = buffer RA; push rs RA {}; print rs[0].a " " (tra rs) "\n"; }
fn pg = { push grs RA {}; print grs[0].a " " (tgr ()) "\n"; }
fn pq rx rchan int = { push grs RA {}; print grs[0].a " " (try recv rx) "\n"; }
fn kw = { var a = arr 4 byte; print a " " (zap a) "\n"; }
fn fstr p ref buffer RA -> ref RA = ref p[0]
fn byv p ref buffer RA -> RA = p[0]
fn pr = { var rs = buffer RA; push rs RA {}; print (fstr rs).a " " (tra rs) "\n"; }
fn fp = { var rs = buffer RA; push rs RA {}; for _ in (fstr rs).a { trim rs; }; }
fn pi c bool = { var rs = buffer RA; push rs RA {}; push rs RA {}; print (if c then ref rs[0] else ref rs[1]).a " " (tra rs) "\n"; }
fn py = { var rs = buffer RA; push rs RA {}; print (copy (fstr rs)).a " " (tra rs) "\n"; }
fn fy = { var rs = buffer RA; push rs RA {}; for _ in (copy (ref rs[0])).a { trim rs; }; }
fn ky = { var rs = buffer RA; push rs RA {}; let c = copy (fstr rs); print c.a " " (tra rs) "\n"; }
fn pe c bool = { var bs = buffer byte; var cs = buffer byte; push bs 1; push cs 2; print (if c then bs else cs) " " (tb cs) "\n"; }
fn pw c bool = { var ra = buffer RA; var rb = buffer RA; push ra RA {}; push rb RA {}; print (if c then ref ra[0] else ref rb[0]).a " " (tra rb) "\n"; }
fn pwc c bool = { var ra = buffer RA; var rb = buffer RA; push ra RA {}; push rb RA {}; print (copy (if c then ref ra[0] else ref rb[0])).a " " (tra rb) "\n"; }
fn fwc c bool = { var ra = buffer RA; var rb = buffer RA; push ra RA {}; push rb RA {}; for _ in (copy (if c then ref ra[0] else ref rb[0])).a { trim rb; }; }
fn kx c bool = { var ra = buffer RA; var rb = buffer RA; push ra RA {}; push rb RA {}; let x = copy (if c then ref ra[0] else ref rb[0]); trim rb; print x.a "\n"; }
type BB = rec n int, rs buffer RA
fn swapbb q ref BB -> int = { trim q.rs; 0; }
fn pb2 c bool = { var b1 = BB {}; var b2 = BB {}; push b1.rs RA {}; push b2.rs RA {}; print (if c then b1 else b2).rs[0].a " " (swapbb b1) "\n"; }
fn fb2 c bool = { var b1 = BB {}; var b2 = BB {}; push b1.rs RA {}; push b2.rs RA {}; for _ in (if c then b1 else b2).rs[0].a { trim b1.rs; }; }
type HR = rec r ref RA
type HV = rec v view RA
fn mkhr q ref buffer RA -> HR = HR { r = ref q[0] }
fn mkhvv q ref buffer RA -> HV = HV { v = q[0..1] }
fn pt = { var rs = buffer RA; push rs RA {}; print (mkhr rs).r.a " " (tra rs) "\n"; }
fn ft2 = { var rs = buffer RA; push rs RA {}; for _ in (mkhvv rs).v[0].a { trim rs; }; }
type RN = rec b buffer 8 byte, n int
fn trrn q ref buffer RN -> int = { trim q; 0; }
fn pbn = { var rs = buffer RN; push rs RN {}; print rs[0].b " " (trrn rs) "\n"; }
fn fbn = { var rs = buffer RN; push rs RN {}; for _ in rs[0].b { trim rs; }; }
fn kbr = { var r = RN {}; push r.b 1; for _ in r.b { trim r.b; }; }
fn kbn = { var cb = buffer 3 byte; push cb 1; for _ in cb { trim cb; }; }
type HI = rec v view Item
fn usehi h HI -> int = 0
fn kcw c bool = { var xs = buffer Item; push xs Item { 1, 0 }; var ys = buffer Item; push ys Item { 1, 0 }; var h1 = HI { v = xs[0..1] }; var h2 = HI { v = ys[0..1] }; var zs = buffer Item; push zs Item { 1, 0 }; let _ = usehi (copy (if c then ref h1 else ref h2)); trim zs; }
fn kwf c bool = { var zs = buffer Item; var xs = buffer Item; var ys = buffer Item; push xs Item { 1, 0 }; push ys Item { 1, 0 }; for _ in (if c then xs[0..1] else ys[0..1]) { trim zs; }; }
fn kwp c bool = { var zs = buffer byte; var xs = buffer byte; var ys = buffer byte; push xs 1; push ys 1; print (if c then xs[0..1] else ys[0..1]) " " (tb zs) "\n"; }
fn kv = { var rs = buffer RA; push rs RA {}; print (byv rs).a " " (tra rs) "\n"; }
fn kc c bool = { var rs = buffer RA; push rs RA {}; push rs RA {}; print (if c then rs[0].a else rs[1].a) " " (tra rs) "\n"; }
fn kf c bool = { var rs = buffer RA; push rs RA {}; push rs RA {}; for _ in (if c then rs[0].a else rs[1].a) { trim rs; }; }
fn cell = {}
fn main = { let t = spawn coro cell (); let _ = await t; }
