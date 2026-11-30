-- expect: E038 main:1 Unused color
-- expect: E038 writes:1 Unused count
-- expect: E038 split:1 Unused lost
-- expect: E038 branches:1 Unused x
-- expect: E038 patterns:1 Unused contents
-- expect: E038 patterns:2 Unused payload
-- expect: E038 patterns:3 Unused index
-- expect: E038 patterns:4 Unused message
-- expect: E038 generic:1 Unused spare
-- expect: E038 first:1 Unused hidden
-- A call in statement position may discard the asset hash. Naming it requires a use.
fn sendasset -> arr 32 byte = { print "asset"; arr 32 byte }

fn main = {
  let color = sendasset ()
  sendasset ()
}

fn writes = { var count = 0; count = 1 }
fn pair -> int, int = 1, 2
fn split -> int = { let keep, lost = pair (); keep }

fn branches yes bool = {
  if yes then { let x = 1; print x } else { let x = 2 }
}

fn patterns ch rchan int, v opt int = {
  if let contents = v then print 1
  match v { Some payload => print 2; None => {} }
  for index in 0..2 {}
  select { recv ch message => {}; default => {} }
}

fn generic value = { let spare = value }
fn instances = { generic 1; generic false }

global first int = { let hidden = 1; second }
global second int = { let x = 2; x }
