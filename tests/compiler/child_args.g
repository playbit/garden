-- run: arguments: 42
fn take a int, m cap Memory, b bool, r rchan int, c int, d int, e bool, tx wchan int = {
  assert b && !e
  assert memsize m == 4096
  try send tx (a + c + d + try recv r)
}
fn main = {
  let input, r = channel int 1
  let tx, output = channel int
  let m = try memcreate 4096
  try send input 10
  let child = try spawn cell take 11 (clone m) true r 12 9 false tx
  let answer = try recv output
  assert try await child == 0
  print "arguments: " answer "\n"
}
