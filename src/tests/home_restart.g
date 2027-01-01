-- A Home that stops in the middle of a request, for tests/home-restart.py.
-- Each boot on the same store goes on where the last one stopped.
persist stage int

persist kept buffer 8 hosting.Worker

-- Nobody waits for the worker any more, and no page asks about it.
fn main = {
  use sys.home.workers
  workers.pace = 40ms
  let doors, opened = channel std.service.Open 1
  workers.offer doors
  workers.open ()
  workers.supply "a program that the worker only pretends to run" "-- run: hello from a worker\n"
  for w in 0..kept.len { push hosting.workers kept[w] }
  hosting.account = home_workers.filled 9
  let service = spawn coro hosting.serve opened
  let keeping = spawn coro workers.keeper
  workers.account 1
  if stage == 0 then leave sys.hosting.ACQUIRE else if stage == 1 then {
    over 1
    assert workers.jobs[0].ran == workers.Unsent && hosting.workers[0].released && asked sys.hosting.ACQUIRE == 0
    print "home_restart: the worker was found and released\n"
    leave sys.hosting.LAUNCH
  } else {
    over 2
    let j = ref workers.jobs[1]
    assert j.ran == workers.Finished && std.compute.passed (ref j.result) && std.ap.equal j.result.output hosting.WORDS && hosting.workers[1].released
    assert asked sys.hosting.ACQUIRE == 0 && asked sys.hosting.LAUNCH == 0
    print "home_restart: the outcome was found\n"
  }
  print "home_restart: ok\n"
  drop service
  drop keeping
}

fn asked kind u32 -> int = hosting.asked[int kind]

fn over n int = {
  use sys.home.workers
  let deadline = monotime () + 6sec
  while workers.jobs.len != n || !workers.finished (ref workers.jobs[n - 1]) {
    if monotime () > deadline then panic "the job did not end\n"
    std.time.sleep 5ms
  }
}

-- The service has carried out the request, and this Home never hears so.
fn leave kind u32 = {
  use sys.home.workers
  workers.shown = true
  workers.poke ()
  while !workers.listed { std.time.sleep 5ms }
  hosting.holds = kind
  workers.start 1 (arr 16 byte)
  while !hosting.held { std.time.sleep 5ms }
  trim kept
  for w in 0..hosting.workers.len { push kept hosting.workers[w] }
  stage = stage + 1
  commit kept
  commit stage
}
