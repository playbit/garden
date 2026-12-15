-- Cancel the first reader and a concurrent waiter before either runs.
-- Queue the opener too. An explicit yield could drain the boot message
-- before the first reader runs, hiding a premature return.
fn main = {
  let first = spawn coro std.start.read ()
  let second = spawn coro std.start.read ()
  drop first
  drop second
  let opening = spawn coro exercise 1
  try await opening
}
