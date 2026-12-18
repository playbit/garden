-- run: 10 10
-- Keep the first argument by value while the second changes its source.
type Box = rec n int
fn change a ref Box -> int = { a.n = 10; 3 }
fn read a Box, x int -> int = a.n + x
fn main = {
  var a = Box { 7 }
  print (read a (change a)) " " a.n "\n"
}
