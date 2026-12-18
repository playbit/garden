-- run: snap_roots: first child sees 1, second child sees 2
-- Both readers report their values after the second commit. Each also reads a separately
-- stored object whose live first element differs from its committed one.
persist count int

persist values buffer int

fn main = {
  count = 1
  trim values
  push values 1
  commit count values
  values[0] = 99
  let a, first = channel int
  let ask1, wait1 = channel int
  let child1 = try spawn cell reader.observe "chess" a wait1 in shared
  count = 99
  values[0] = 98
  try send ask1 0
  assert try recv first == 1
  count = 2
  values[0] = 2
  commit count values
  let b, second = channel int
  let ask2, wait2 = channel int
  let child2 = try spawn cell reader.observe "chess2" b wait2 in shared
  try send ask1 0
  try send ask2 0
  let v1 = try recv first
  let v2 = try recv second
  assert v1 == 1
  assert v2 == 2
  drop ask1
  drop ask2
  assert try await child1 == 0
  assert try await child2 == 0
  print "snap_roots: first child sees " v1 ", second child sees " v2 "\n"
}
