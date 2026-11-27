-- expect: ok
-- build: E030 main:2 Persistent chess needs shared
persist n int in shared
fn read = { let w, r = endpoint int; try send w n }
fn main = {
  let a, b = channel int
  let child = try spawn (prog read) "chess" a
}
