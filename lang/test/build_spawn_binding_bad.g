-- expect: ok
-- build: E030 main:1 Persistent a has an unused or repeated binding shared
-- build: E030 main:2 Persistent b has an unused or repeated binding extra
-- A storage namespace named twice after in, and one the function never reads.
persist count int in shared
persist other int in extra
fn reader = { print count "\n" }
fn main = {
  let _ = try spawn cell reader "a" in shared shared
  let _ = try spawn cell reader "b" in extra shared
  print other "\n"
}
