-- run: binary 171 205
-- A binary constant is the digest itself. Assignment takes a copy.
const IMAGE str = "ab000000000000000000000000000000000000000000000000000000000000cd"

fn worker = exit 0

fn main = {
  let a = binary IMAGE
  var b = binary IMAGE
  b[0] = 1
  assert b[0] != a[0]
  let _ = prog worker
  let _ = prog main
  let _ = sourceof worker
  print "binary " a[0] " " a[31] "\n"
  exit 0
}
