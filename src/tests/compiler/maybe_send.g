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

type Point = rec x u16, y u16

global paused opt wchan arr Point

-- The second send waits for a buffered slot. A receiver refilling
-- that slot takes a parked select arm with an element count.
fn batches tx wchan arr Point = {
  var items = arr 2 Point
  for i in 1..4 {
    items[1] = Point { u16 i, 23 }
    select { send tx (copy items[0..2]) ok => assert ok }
  }
}

fn points = {
  let tx, rx = channel arr Point 1
  let active = Some tx
  var items = arr 2 Point
  items[0] = Point { 5, 11 }
  items[1] = Point { 17, 23 }
  select {
    send paused (copy items[0..2]) _ => panic "disabled"
    send active (copy items[0..2]) ok => assert ok
    default => panic "full"
  }
  select {
    recv rx batch => {
      let data = try batch
      assert data.len == 2 && data[0].y == 11 && data[1].x == 17
    }
    default => panic "empty"
  }
}

fn main = {
  points ()
  let source, sink = channel arr Point 1
  let producer = spawn coro batches source
  yield ()
  for i in 1..4 {
    let batch = try recv sink
    assert batch.len == 2 && batch[1].x == u16 i
  }
  assert await producer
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
