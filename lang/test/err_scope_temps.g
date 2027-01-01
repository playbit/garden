-- expect: E021 temp:1 RootEscapes a temporary -> the branch's value
-- expect: E021 either:1 RootEscapes a -> the block's value
-- expect: E021 ifcopy:1 RootEscapes a temporary -> the result
-- expect: E021 armcopy:1 RootEscapes a temporary -> the result
-- expect: E021 blockcopy:1 RootEscapes a temporary -> the result
-- expect: E021 views:2 RootEscapes t -> the result
-- expect: E021 elsecopy:1 RootEscapes a temporary -> the branch's value
-- expect: E021 resliced:1 RootEscapes a temporary -> the branch's value
-- expect: E021 callpart:1 RootEscapes a temporary -> the result
-- expect: E021 callpartlet:1 RootEscapes a temporary -> v
-- expect: E021 somepart:2 RootEscapes a temporary -> v
-- expect: E021 somerest:2 RootEscapes a temporary -> v
-- expect: E021 somechoice:2 RootEscapes a temporary -> v
-- expect: E021 nonechoice:2 RootEscapes a temporary -> v
-- expect: E021 readout:1 RootEscapes hb -> the block's value
-- expect: E021 deeper:1 RootEscapes a -> the block's value
-- expect: E021 selcopy:1 RootEscapes a temporary -> the result
-- expect: E021 selviews:2 RootEscapes t -> the result
-- What a scope's value points into ends with the scope (lang.md 2,
-- "Binding and references"), beside err_borrow_roots.g's bindings that
-- hold their data stacks and err_scope_value.g's that are refused. A
-- view into a temporary of a branch's statement that is a C local, a
-- call's fixed-size result, is refused at the branch's end (temp), the
-- else branch's borrowed as the then branch's is (elsecopy), and through
-- a slice of a view read out of a construction (resliced). Of a block's
-- buffer and its arr, the view either may be is held to the arr, a C
-- local, and refused (either), and so is one a join with a deeper
-- temporary dropped (deeper). A reference read out of a value bound in
-- the scope points where its references do, which is not known
-- (readout). What Some wraps is a copy, so a slice out of it is the
-- temporary's (somepart, somerest, somechoice, nonechoice), and a number or a view
-- that it holds is not (somecount, someview), nor what lies behind a
-- reference in it (somefar, pickfar), and an option of a fixed array is
-- the array itself (somefixed). A slice out of a call's result or out of a
-- construction lies in a data stack, so it leaves a branch and is read in
-- the statement (armslice). A choice of fixed-size values is a copy in a temporary, so
-- a slice of it is the temporary's and not its first branch's (ifcopy,
-- armcopy, blockcopy, selcopy); a slice of a match or a select of
-- references is rooted in every branch's root (views, selviews); and a
-- call's result lies in its own temporary, which a slice of a part of
-- it is in (callpart, callpartlet). fine borrows a block's buffer, held,
-- and within their statement a call's buffer, an arm's view into one and
-- a view read out of a call's result that points into one, data stacks.
type Item = rec id int, w float
type Hold = rec v view Item, b buffer Item
type H = rec r view Item, xs arr 4 Item
type HB = rec r view Item, b buffer Item
type Pair = enum Both v view Item, b buffer Item | Neither
type HV = rec r view Item, n int
global gfa arr 4 Item
global gfb arr 4 Item
fn usev s view Item -> int = s[0].id
fn mkarr -> arr 4 Item = gfa
fn mkbuf n int -> buffer Item = { var v = buffer Item; push v Item { n, 0 }; v; }
fn mkh a view Item, n int -> H = { var x = arr 4 Item; x[0].id = n; H { a, x }; }
fn mkhb a view Item, n int -> HB = HB { a, mkbuf n }
fn mkhv a view Item, n int -> HV = HV { a, n }
fn temp c bool -> int = usev (if c then (mkarr ())[0..1] else gfb[0..1])
fn either c bool, d bool -> int = usev (if c then {
  var t = mkbuf 1
  var a = arr 4 Item
  if d then t[0..1] else a[0..1]
} else gfb[0..1])
fn ifcopy c bool -> view Item = (if c then gfa else gfb)[0..1]
fn armcopy o opt int -> view Item = (match o { Some _ => gfa; None => gfb; })[0..1]
fn blockcopy -> view Item = { gfa; }[0..1]
fn views o opt int, a view Item -> view Item = {
  var t = mkbuf 5
  (match o { Some _ => a; None => t[0..1]; })[0..1]
}
fn elsecopy c bool -> int = usev (if c then gfb[0..1] else { var a = arr 4 Item; a[0].id = 5; a; })
fn resliced c bool -> int = usev (if c then Hold { v = (mkarr ())[0..1], b = mkbuf 1 }.v[0..1] else gfb[0..1])
fn callpart -> view Item = (mkh gfa[0..1] 7).xs[0..2]
fn callpartlet -> int = { let v = (mkhb gfa[0..1] 7).b[0..1]; usev v; }
type HS = rec n int, s str
fn somepart -> int = { let x = HS { 1, "abc" }; let v = { (try (Some x)).s; }; v.len; }
fn somerest -> int = { let x = HS { 1, "abc" }; let v = (try (Some x)).s[0..1]; v.len; }
fn somecount -> int = { let x = HS { 1, "abc" }; let n = (try (Some x)).n; n + (try (Some x)).s.len; }
fn somechoice c bool -> int = { let x = HS { 1, "abc" }; let v = (try (if c then Some x else None)).s; v.len; }
fn nonechoice c bool -> int = { let o = Some (HS { 1, "abc" }); let v = (try (if c then o else None)).s; v.len; }
type FA = rec a arr 4 byte, n int
fn somefixed -> int = { var x = FA { arr 4 byte, 1 }; x.a[0] = 1; let v = (try (Some x)).a[0..2]; v.len; }
type FS = rec r ref HS, s str
fn somefar -> int = { var x = HS { 1, "abc" }; let v = (try (Some (FS { ref x, "b" }))).r.s; v.len; }
fn pickfar c bool -> int = { var x = HS { 1, "abc" }; let v = (try (if c then Some (FS { ref x, "b" }) else None)).r.s; v.len; }
fn mkhs n int -> HS = HS { n, "abc" }
fn lens s str -> int = s.len
fn armslice c bool -> int = lens (if c then (mkhs 1).s else HS { 2, "ab" }.s)
fn someview a view Item -> int = { let h = HV { a, 1 }; let w = (try (Some h)).r; usev w; }
fn readout c bool -> int = usev (if c then {
  var t = mkbuf 5
  var hb = HB { t[0..1], mkbuf 1 }
  hb.r
} else gfb[0..1])
fn deeper c bool, d bool -> int = usev (if c then {
  var a = arr 4 Item
  a[0].id = 5
  if d then (mkbuf 1)[0..1] else a[0..1]
} else gfb[0..1])
fn selcopy r rchan int -> view Item = (select { recv r _ => gfa; default => gfb; })[0..1]
fn selviews r rchan int, a view Item -> view Item = {
  var t = mkbuf 5
  (select { recv r _ => a; default => t[0..1]; })[0..1]
}
fn fine c bool -> int = {
  let x = usev (if c then {
    var t = mkbuf 1
    let k = 0
    t[k..k + 1]
  } else gfb[0..1]) + usev (if c then (mkbuf 4)[0..1] else gfb[0..1])
  let y = usev (if c then match (Both { v = (mkbuf 1)[0..1], b = mkbuf 2 }) {
    Both v _ => v
    Neither => gfa[0..1]
  } else gfa[0..1])
  x + y + usev (if c then (mkhv (mkbuf 1)[0..1] 7).r else gfa[0..1])
}
