-- run: child: 42
fn idle = exit 0
fn worker a int, b int, c int, d int = exit (a + b + c + d)
fn main = {
  let i = try spawn cell idle
  assert try await i == 0
  let w = try spawn cell worker 3 5 13 21
  let n = try await w
  assert n == 42
  if let _ = await w then panic "second completion"
  print "child: " n "\n"
  exit 0
}
