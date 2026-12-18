-- run: main:2 buffer grown while its element was built
-- run: (a fault record)
type Box = rec name str
fn grow rows ref buffer Box -> Box = {
  push rows Box { "first" }
  Box { "second" }
}
fn main = {
  var rows = buffer Box
  push rows (grow rows)
}
