-- run: 6 1 2
type Box = rec n int
fn add n ref int = { n = (copy n) + 1 }
fn main = {
  var n = 5
  add n
  var v = arr 3 int
  add v[1]
  var box = Box { 1 }
  add box.n
  print n " " v[1] " " box.n "\n"
}
