-- run: optional send: 42
-- The payload of a disabled arm is not evaluated.
type Ports = rec picked opt wchan u32, copies opt wchan bool

global calls int

fn pick -> u32 = {
  calls = calls + 1
  u32 42
}

fn offer p ref Ports -> bool = select {
  send p.picked (pick ()) ok => ok
  default => false
}

fn main = {
  var p = Ports { }
  assert !offer p
  assert calls == 0
  let tx, rx = channel u32 1
  p.picked = Some tx
  assert offer p
  assert !offer p
  assert calls == 2
  let a, b = channel bool 1
  p.copies = Some a
  select {
    send p.copies true ok => assert ok
    default => panic "full"
  }
  assert try recv b
  print "optional send: " (try recv rx) "\n"
}
