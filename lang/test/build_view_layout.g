-- expect: ok
-- build: E026 main:1 Stacks opt str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- build: E026 main:2 Stacks arr str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- What a view reaches has a layout, in a parameter, a result and a field as
-- in a local.
type Row = rec n int, cells view arr str
fn count xs view opt str -> int = xs.len
fn cells -> view opt str = { panic "none" }
fn row -> Row = { panic "none" }
fn total r Row -> int = r.n
fn main = {
  print (count (cells ())) "\n"
  print (total (row ())) "\n"
}
