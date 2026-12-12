-- expect: E010 main:1 Literal bedrock needs a nonzero constant SHA-256 in lowercase hex
fn main = {
  bedrock "0000000000000000000000000000000000000000000000000000000000000000"
}
