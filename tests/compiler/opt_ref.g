-- run: 7 23
-- None is the null pointer. The other case aliases its argument.
fn set x opt ref int = { if let p = x then p = 23 }

fn main = {
  var n = 7
  set None
  print n " "
  set n
  print n "\n"
  exit 0
}
