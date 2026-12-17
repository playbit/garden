-- tests.stacks_out: a spawn coro loop that runs out of data stacks (lang.md 3,
-- "Stacks are a coroutine's"; docs/lang_plan.md A6b). Every hold takes
-- one stack for its buffer and parks on a recv that nothing answers, and
-- main keeps its tasks in a buffer so that none is dropped; the 64 stacks
-- less the static ones run out, and the spawn coro that finds none left ends the
-- cell with the root's name and need, then the fault record. The count
-- printed before the loop is how many a cell has to give.
-- run: stacks_out: 64 stacks, 1 static
-- run: stacks: spawn coro hold needs 1, none left
-- run: (a fault record)

fn hold src rchan int -> int = {
  var xs = buffer int
  push xs 1
  let v = try recv src
  v + xs.len
}

fn main = {
  let _, rx = channel int
  var tasks = buffer task int
  print "stacks_out: 64 stacks, 1 static\n"
  loop {
    let t = spawn coro hold (clone rx)
    push tasks t
  }
}
