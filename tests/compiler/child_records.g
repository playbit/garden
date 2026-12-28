-- run: peer 1 2
-- run: peer 10 20 4096 100000 7
-- run: order 1 2 5 5 6 6 7
-- run: sum 111
-- A child takes several records and arrays among its other arguments. They
-- carry channel ends and Memory at any place, have sizes that are no
-- multiple of eight, and hold the values of their own turn.
type Ports = rec input rchan int, out wchan int, tag byte
type Named = rec name arr 3 byte, more opt rchan int, out opt wchan int
type Kind = enum Number n int | Empty
type Plain = rec kind Kind, scale float, last opt int
type Count = rec bytes arr 5 byte, n int

fn peer first Ports, memory cap Memory, name arr 3 byte, second rchan int, named Named, epoch arr 2 u64, plain Plain, yes bool = {
  let middle = named.name[1]
  var rest = named
  if let _ = rest.more then panic "an end nobody sent"
  let a = try recv first.input
  let b = try recv second
  print "peer " a " " b "\n"
  let n = match plain.kind { Number v => v; Empty => 0 }
  assert yes && n == 1000000 && plain.scale == 2.5 && first.tag == 5
  print "peer " middle " " name[2] " " (memsize memory) " " epoch[1] " " (try plain.last) "\n"
  try send first.out (a + 100)
  if let out = rest.out then try send out (b + 8)
}

fn step a ref arr 5 byte -> int = {
  a[0] = a[0] + 1
  int a[0]
}
fn add c ref Count -> int = {
  c.n = c.n + 1
  c.n
}
fn order a arr 5 byte, b int, c Count, d int, e Count, f int, g arr 3 byte = {
  print "order " a[0] " " b " " c.n " " (d - 1) " " e.n " " (f - 1) " " g[2] "\n"
}

fn main = {
  let a, input = channel int 1
  let b, second = channel int 1
  let out, results = channel int 2
  let other = clone out
  try send a 1
  try send b 2
  var name = arr 3 byte
  name[1] = 10
  name[2] = 20
  var epoch = arr 2 u64
  epoch[1] = 100000
  let cell = try spawn cell peer Ports { input, out, 5 } (try memcreate 4096) name second Named { name = name, out = Some other } epoch Plain { Number { 1000000 }, 2.5, Some 7 } true
  assert try await cell == 0
  var bytes = arr 5 byte
  bytes[0] = 1
  var count = Count { bytes, 5 }
  name[2] = 7
  let last = try spawn cell order bytes (step bytes) count (add count) count (add count) name
  assert try await last == 0
  print "sum " (try recv results + try recv results) "\n"
}
