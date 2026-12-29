-- expect: ok
-- build: E025 main:0 Schema Request holds task int, which stays in its cell
-- An entry argument may not hold a task, which stays in its cell.
type Request = rec work task int
fn main r Request = drop r
