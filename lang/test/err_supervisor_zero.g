-- expect: E010 main:1 Literal supervisor needs a nonzero constant SHA-256 in lowercase hex
fn main = {
  supervisor "0000000000000000000000000000000000000000000000000000000000000000"
}
