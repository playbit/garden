-- run: optional send: 42
-- The payload of a disabled arm is not evaluated.
type Ports = rec picked opt wchan u32, copies opt wchan bool

global calls int

type Action = enum#u32 Read#1 | Write#2

global actions opt wchan Action
global messages opt wchan arr byte

fn deliver -> bool = select {
  send messages (encode (pick ())) ok => ok
  default => false
}

fn dispatch -> bool = select {
  send actions Write ok => ok
  default => false
}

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
  assert !dispatch () && !deliver () && calls == 2
  let sendaction, receiveaction = channel Action 1
  actions = Some sendaction
  assert dispatch () && try recv receiveaction == Write
  let pushmsg, readmsg = channel arr byte 1
  messages = Some pushmsg
  assert deliver () && calls == 3
  let bytes = try recv readmsg
  assert try decode u32 bytes == 42
  print "optional send: " (try recv rx) "\n"
}
