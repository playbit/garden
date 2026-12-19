-- run: 23 41 64
-- run: ok reversed
-- Exercise stacked incoming arguments and the frame record beyond
-- the largest scaled load or store displacement. Both return registers
-- must survive the shared restore, including its address calculations.
fn test a int, b int, c int, d int, e int, f int, g int, h int, i int -> str = {
  var data = arr 4097 int
  data[0] = a
  data[4096] = i
  if data[0] > data[4096] then return "reversed"
  print data[0] " " data[4096] " " (data[0] + data[4096]) "\n"
  "ok"
}
fn main = {
  let first = test 23 1 2 3 4 5 6 7 41
  let second = test 41 1 2 3 4 5 6 7 23
  print first " " second "\n"
}
