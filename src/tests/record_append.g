-- Append fixed records to a growable Garden buffer.
type Record = rec id int, payload arr 63 int

const COUNT int = 5000
const BATCH int = 100

fn word j int, seed int -> int = 72340172838076673 * (j + seed + 1)

fn fill xs ref buffer Record, n int, first int, seed int = {
  var row = Record { }
  for j in 0..63 { row.payload[j] = word j seed }
  for i in 0..n {
    row.id = first + i
    push xs row
  }
}

fn verify xs ref buffer Record, n int, first int, seed int -> int = {
  assert xs.len == n
  var sum = 0
  for i in 0..n {
    assert xs[i].id == first + i
    sum = sum + xs[i].id
    for j in 0..63 {
      let v = xs[i].payload[j]
      assert v == word j seed
      sum = sum + v / 4294967296 + v % 4294967296
    }
  }
  sum
}

fn ns t int, freq int -> int = t / freq * 1000000000 + t % freq * 1000000000 / freq

fn sample xs ref buffer Record, label str, seed int, freq int = {
  let start = cpuTicks ()
  fill xs COUNT 0 seed
  let elapsed = cpuTicks () - start
  let sum = verify xs COUNT 0 seed
  print "record_append: " label " ns " (ns elapsed freq) " checksum " sum "\n"
}

fn frames xs ref buffer Record, release bool, freq int = {
  var elapsed = 0
  var sum = 0
  for b in 0..COUNT / BATCH {
    let first = b * BATCH
    let seed = b % 4 + 1
    let start = cpuTicks ()
    if release then trim xs else xs = buffer Record
    fill xs BATCH first seed
    elapsed = elapsed + (cpuTicks () - start)
    sum = sum + verify xs BATCH first seed
  }
  let label = if release then "batches-trim" else "batches-reuse"
  print "record_append: " label " ns " (ns elapsed freq) " checksum " sum "\n"
}

fn main = {
  let freq = cpuHz ()
  var xs = buffer Record
  sample xs "fresh" 1 freq
  trim xs
  sample xs "after-trim" 2 freq
  xs = buffer Record
  sample xs "reused" 3 freq
  trim xs
  fill xs BATCH 0 1
  frames xs true freq
  frames xs false freq
  print "record_append: ok\n"
  exit 0
}
