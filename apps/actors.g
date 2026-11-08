-- apps/actors.g: the actors example of lang.md 4 with go worker in place
-- of spawn (docs/lang_plan.md A6b): an unbuffered jobs channel and a
-- buffered results channel, each as its two handles; two workers, the
-- first given clones of the receiving and sending handles and the second
-- the last holders, which move into it; three jobs sent and three results
-- received in order; then drop jobs, the last wchan int, ends both workers'
-- loops and main awaits them. Exit 0.
-- run: actors: 10 20 30
-- run: actors: the workers ended
fn main = {
  let jobs, work = channel int;
  let done, results = channel int 16;
  let w = go worker (clone work) (clone done);
  let w2 = go worker work done;
  for i in 1..4 { try send jobs i; };
  print "actors:";
  for i in 1..4 { let r = try recv results; assert r == i * 10; print " " r; };
  print "\n";
  drop jobs;
  try await w;
  try await w2;
  print "actors: the workers ended\n";
  exit 0;
};
fn worker work rchan int, done wchan int = { for v in work { try send done (v * 10); }; };
