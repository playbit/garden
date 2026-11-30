-- expect: ok
-- build: E030 main:2 Persistent chess needs shared
persist n int in shared
fn read = { let w, _ = endpoint int; try send w n }
fn main = {
  let a, _ = channel int
  let _ = try spawn (prog read) "chess" a
}
