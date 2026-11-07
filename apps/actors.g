-- apps/actors.g: the actors example of lang.md 4 with go worker in place
-- of spawn (docs/lang_plan.md A6): an unbuffered jobs channel, a buffered
-- results channel, three jobs sent and three results received in order,
-- then close jobs ends the worker's loop and main awaits it. Exit 0.
-- run: actors: 10 20 30
-- run: actors: the worker ended
fn main = {
  let jobs = channel int;
  let results = channel int 16;
  let w = go worker jobs results;
  for i in 1..4 { try send jobs i; };
  print "actors:";
  for i in 1..4 { let r = try recv results; assert r == i * 10; print " " r; };
  print "\n";
  close jobs;
  try await w;
  print "actors: the worker ended\n";
  exit 0;
};
fn worker jobs chan int, results chan int = { for v in jobs { try send results (v * 10); }; };
