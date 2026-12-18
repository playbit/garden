-- run: 23 41 64
-- Exercise stacked incoming arguments and the frame record beyond
-- the largest scaled load or store displacement.
fn test a int, b int, c int, d int, e int, f int, g int, h int, i int = {
  var data = arr 4097 int
  data[0] = a
  data[4096] = i
  print data[0] " " data[4096] " " (data[0] + data[4096]) "\n"
}
fn main = { test 23 1 2 3 4 5 6 7 41 }
