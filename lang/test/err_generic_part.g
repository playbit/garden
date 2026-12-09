-- expect: E008 main:13 Type expected wchan opt T, got wchan int
-- expect: E008 main:14 Type expected rchan opt T, got rchan int
-- expect: E008 main:15 Type expected view opt T, got buffer int
-- expect: E008 main:16 Type expected slice opt T, got buffer int
-- expect: E008 main:17 Type expected ref opt T, got int
-- expect: E008 main:18 Type expected task opt T, got task int
-- expect: E008 main:19 Type expected arr 4 opt T, got arr 4 int
-- expect: E008 main:20 Type expected wchan opt T, got wchan int
-- expect: E008 main:21 Type expected wchan opt T, got wchan int
-- expect: E008 main:22 Type expected opt view int, got opt buffer int
-- A part of a generic parameter's type is the type itself (lang.md 2,
-- "Types"): a channel's message type, an element, a reference's target and
-- a task's result take no conversion of a value, so an int is no opt int
-- there, since a wchan int and a wchan opt int hold different bytes; the
-- same for a block's result and a generic record's field. An opt's
-- element keeps its bytes too, so an opt buffer is no opt view. The
-- value's whole type keeps its conversions: a buffer at a view, a place at
-- a ref and a T at an opt T, which the calls after the refused ones are,
-- with the parts that are the type itself, a packed enum under a ref among
-- them.
type May T = enum Has v T | Not
type Pick = rec id int, s packed May int
type Chan T = rec ch wchan opt T
fn sent ch wchan opt T, x T -> int = 1
fn got ch rchan opt T -> int = 1
fn seen xs view opt T -> int = xs.len
fn read xs slice opt T -> int = xs.len
fn held r ref opt T -> int = 1
fn done t task opt T -> int = 1
fn four xs arr 4 opt T -> int = 1
fn made f (fn -> wchan opt T) -> int = 1
fn tight r ref packed May T -> int = 1
fn maybe x opt T -> int = 1
fn span xs opt view T -> int = 1
fn one -> int = 1
fn some -> opt int = 1
fn fours -> arr 4 int = arr 4 int
fn ofours -> arr 4 opt int = arr 4 opt int
fn obuf -> opt buffer int = buffer int
fn main = {
  let tx, rx = channel int
  let otx, orx = channel opt int
  var b = buffer int
  var ob = buffer opt int
  var n = 5
  var o = some ()
  var p = Pick { 1, Has { 2 } }
  let t = spawn coro one ()
  let ot = spawn coro some ()
  let a = fours ()
  let oa = ofours ()
  let wb = obuf ()
  print (sent tx 5)
  print (got rx)
  print (seen b)
  print (read b)
  print (held n)
  print (done t)
  print (four a)
  print (made { tx })
  let _ = Chan { tx }
  print (span wb)
  print (sent otx 5) (got orx) (seen ob) (read ob) (held o) (done ot) (four oa) (made { otx })
  print (maybe 5) (maybe o) (span b) (span ob) (tight p.s)
  let _ = Chan { otx }
}
