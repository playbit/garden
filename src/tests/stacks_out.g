-- tests.stacks_out: coroutines that together hold more than a cell's 64
-- data stacks (lang.md 5). Every hold parks with two buffers on a recv that
-- nothing answers, and main keeps its tasks in a buffer, so that none is
-- dropped. A hold takes its stacks when it runs. The buffer that finds none
-- free ends the cell with its function and statement, then the fault record.
-- run: stacks_out: 64 stacks
-- run: stacks: all 64 hold a value at hold, statement 3
-- run: (a fault record)

fn hold src rchan int -> int = {
  var xs = buffer int
  push xs 1
  var ys = buffer int
  push ys 2
  let v = try recv src
  v + xs.len + ys.len
}

fn main = {
  let _, rx = channel int
  var tasks = buffer task int
  print "stacks_out: 64 stacks\n"
  loop {
    let t = spawn coro hold (clone rx)
    push tasks t
    yield ()
  }
}
