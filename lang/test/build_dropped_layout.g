-- expect: ok
-- build: E026 main:2 Stacks opt str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- build: E026 main:4 Stacks arr str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- What a task or a receiver still holds has a layout where a send that fails
-- or a trim could drop it.
fn mk -> task opt str = { panic "no" }
fn main = {
  let w, r = channel task opt str 1
  let _ = send w (mk ())
  var b = buffer rchan arr str
  trim b
  drop r
  print b.len "\n"
}
