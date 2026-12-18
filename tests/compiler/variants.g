-- run: -1 -128 -69745
-- run: -128 -69745 -1
-- Pass each alternative by value across the call boundary. Replacing
-- the original with a different tag must preserve earlier copies.
type Result = enum Missing | Small n i8 | Pair code byte, delta i32

fn score r Result -> int = match r {
  Small n => int n
  Pair c d => int c + int d
  Missing => -1
}

fn choose small bool -> Result =
  if small then Small { -128 } else Pair { 255, -70000 }

fn main = {
  var r = choose true
  let a = r
  r = choose false
  let b = r
  print (score Missing) " " (score a) " " (score b) "\n"
  r = Missing
  print (score a) " " (score b) " " (score r) "\n"
  exit 0
}
