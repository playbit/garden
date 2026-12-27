-- tests.live_parked: 65 workers park before they build a buffer, then run one
-- at a time.
-- run: live_parked: ok

fn worker start rchan int, done wchan int, id int -> int = {
  let n = try recv start
  var b = buffer int
  for i in 0..n { push b (id + i) }
  var sum = 0
  for v in b { sum = sum + v }
  try send done sum
  id
}

fn main = {
  var start = buffer wchan int
  var tasks = buffer task int
  let done, finished = channel int 1
  for id in 0..65 {
    let w, r = channel int 1
    let t = spawn coro worker r (clone done) id
    push tasks t
    push start w
  }
  var total = 0
  for id in 0..65 {
    assert send start[id] 100
    total = total + try recv finished
  }
  assert total == 100 * (65 * 64 / 2) + 65 * 4950
  print "live_parked: ok\n"
}
