-- tests.actors: the actors example of lang.md 4, across cells
-- (docs/lang_plan.md A7): an unbuffered jobs channel and a buffered results
-- channel, each as its two handles; two workers, each a cell spawned from
-- this binary, the first given clones of the receiving and sending handles
-- and the second the last rchan int, which moves into it; a third cell that
-- only waits, holding the last wchan int of the results. Three jobs sent
-- and three results received, in whatever order two cells make them, so
-- their sum is what is checked. Then drop jobs, the last wchan int, ends
-- both workers' loops and their cells, and the drop of the third cell's
-- handle ends it where it waits, which Bedrock reports; the results channel
-- closes with its last sender, which ends main's loop over it. Exit 0.
-- run: actors: 3 results, sum 60
-- run: bedrock: cell <n>: stopped ...
-- run: actors: the workers ended

fn main = {
  let jobs, work = channel int
  let done, results = channel int 16
  let _, hold = channel int
  let first = try spawn cell worker (clone work) (clone done)
  let second = try spawn cell worker work (clone done)
  let idle = try spawn cell waiter hold done
  for i in 1..4 { try send jobs i }
  var sum = 0
  for _ in 0..3 { sum = sum + try recv results }
  print "actors: 3 results, sum " sum "\n"
  assert sum == 60
  drop jobs
  assert try await first == 0
  assert try await second == 0
  select {
    await idle _ => panic "actors: the waiter ended before its handle was dropped"
    default => { }
  }
  drop idle
  for _ in results { panic "actors: a result nobody sent\n" }
  print "actors: the workers ended\n"
}

fn waiter hold rchan int, done wchan int = { for v in hold { try send done v } }
fn worker work rchan int, done wchan int = { for v in work { try send done (v * 10) } }
