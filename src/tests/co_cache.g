-- Repeated spawn coro and await on one coroutine slot, with an empty control and
-- a buffer of 512-byte records. The first invocation warms the slot.
type Record = rec id int, data arr 63 int

fn empty seed int -> int = seed

fn work rows int, seed int, release bool -> int = {
  var xs = buffer Record
  assert xs.len == 0
  var row = Record { }
  if seed % 2 == 0 then row.data[31] = 91
  for i in 0..rows {
    row.id = seed + i
    push xs row
  }
  assert xs.len == rows
  assert xs[0].id == seed
  let last = xs[rows - 1]
  assert last.data[31] == (if seed % 2 == 0 then 91 else 0)
  if release then trim xs
  last.id
}

fn bench rows int, calls int, release bool, label str, freq int = {
  var start = 0
  for i in 0..calls + 1 {
    if i == 1 then start = cpuTicks ()
    if rows == 0 then {
      let t = spawn coro empty i
      let result = try await t
      assert result == i
    } else {
      let t = spawn coro work rows i release
      let result = try await t
      assert result == i + rows - 1
    }
  }
  let elapsed = cpuTicks () - start
  let ns = elapsed / freq * 1000000000 + elapsed % freq * 1000000000 / freq
  print "co_cache: " label " calls " calls " ns " ns "\n"
}

fn main = {
  let freq = cpuHz ()
  bench 0 4096 false "empty" freq
  bench 4 128 false "2KiB" freq
  bench 2048 32 false "1MiB" freq
  bench 4 128 false "2KiB-after-1MiB" freq
  bench 2048 32 true "1MiB-trim" freq
  print "co_cache: ok\n"
  exit 0
}
