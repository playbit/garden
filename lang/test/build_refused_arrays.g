-- expect: ok
-- build: E026 main:1 Stacks arr H cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- build: E029 main:1 Actor a variable-size message across cells, arr H
-- build: E026 ?:0 Stacks arr str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- build: E024 ?:0 NotFlat arr str holds str
-- An array sent between cells is judged by its elements: an array of
-- records that own slices is a message of its own size, and an array of
-- slices is no message at all.
type H = rec name str, n int
type O = rec w opt wchan arr H
type P = rec w opt wchan arr str
fn c2 a O = print 1
fn c3 a P = print 1
fn main = {
  let b = try spawn cell c2 O { None }
  drop b
  let c = try spawn cell c3 P { None }
  drop c
}
