-- expect: E008 main:9 Type expected wchan opt T, got wchan int
-- expect: E008 main:10 Type expected rchan opt T, got rchan int
-- expect: E008 main:11 Type expected view opt T, got buffer int
-- expect: E008 main:12 Type expected slice opt T, got buffer int
-- expect: E008 main:13 Type expected ref opt T, got int
-- expect: E008 main:14 Type expected task opt T, got task int
-- A part of a generic parameter's type is the type itself (lang.md 2,
-- "Types"): a channel's message type, an element, a reference's target and
-- a task's result take no conversion of a value, so an int is no opt int
-- there, since a wchan int and a wchan opt int hold different bytes. The
-- value's whole type keeps its conversions, an opt's element with it: a
-- buffer at a view, a place at a ref and a T at an opt T, which the calls
-- after the refused ones are.
fn sent ch wchan opt T, x T -> int = 1
fn got ch rchan opt T -> int = 1
fn seen xs view opt T -> int = xs.len
fn read xs slice opt T -> int = xs.len
fn held r ref opt T -> int = 1
fn done t task opt T -> int = 1
fn maybe x opt T -> int = 1
fn span xs opt view T -> int = 1
fn one -> int = 1
fn some -> opt int = 1
fn main = {
  let tx, rx = channel int
  let otx, orx = channel opt int
  var b = buffer int
  var ob = buffer opt int
  var n = 5
  var o = some ()
  let t = spawn coro one ()
  let ot = spawn coro some ()
  print (sent tx 5)
  print (got rx)
  print (seen b)
  print (read b)
  print (held n)
  print (done t)
  print (sent otx 5) (got orx) (seen ob) (read ob) (held o) (done ot)
  print (maybe 5) (maybe o) (span b) (span ob)
}
