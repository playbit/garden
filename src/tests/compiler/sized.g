-- run: typed queues: 42
type Packet = rec id u16, body arr byte

fn sender output wchan std.wgpu.Event = {
  use std.wgpu
  try send output wgpu.Error { wgpu.Device { 7 }, 1, copy "error" }
  let lost = wgpu.Lost { wgpu.Device { 9 }, 2, copy "lost" }
  select { send output lost ok => try ok }
}

fn reader input rchan std.wgpu.Event = {
  let first = select { recv input packet => try packet }
  match first {
    std.wgpu.Error d k m => assert d.id == 7 && k == 1 && m.len == 5 && m[4] == 114
    _ => panic "wrong event"
  }
  if let second = recv input then match second {
    std.wgpu.Lost d k m => assert d.id == 9 && k == 2 && m.len == 4 && m[3] == 116
    _ => panic "wrong loss"
  } else panic "missing event"
}

-- This value can rendezvous directly but cannot fit a Bedrock packet.
fn big output wchan Packet = {
  var bytes = arr 5000 byte
  bytes[4999] = 73
  try send output Packet { 51, copy bytes[0..5000] }
}

-- Two variable slots share 2048 bytes. After a pop the third
-- value must wrap between entries, preserving the shorter second.
fn wrap = {
  let tx, rx = channel Packet 2
  let bytes = arr 1300 byte
  try send tx Packet { 1, copy bytes[0..1300] }
  try send tx Packet { 2, copy bytes[0..400] }
  assert (try recv rx).id == 1
  try send tx Packet { 3, copy bytes[0..1200] }
  assert (try recv rx).id == 2
  let last = try recv rx
  assert last.id == 3 && last.body.len == 1200
}

fn selected input rchan Packet = {
  select {
    recv input packet => {
      let long = try packet
      assert long.body.len == 5000 && long.body[4999] == 73
    }
    until (monotime () + 1000000000) => panic "missing packet"
  }
}

fn main = {
  use std.wgpu
  wrap ()
  let writer, input = channel Packet
  let worker = spawn coro big writer
  yield ()
  selected input
  try await worker
  let tx2, rx2 = channel Packet
  let receiver = spawn coro selected rx2
  yield ()
  big tx2
  try await receiver
  let tx, rx = channel wgpu.Event 2
  sender tx
  let full, unread = channel wgpu.Event 1
  try send full wgpu.Error { wgpu.Device { 1 }, 0, copy "first" }
  select {
    send full wgpu.Error { wgpu.Device { 2 }, 0, copy "full" } _ => panic "no space"
    default => { }
  }
  let _ = try recv unread
  reader rx
  let out, inbox = channel wgpu.Event
  let child = spawn coro sender out
  reader inbox
  try await child
  let pushpacket, packets = channel Packet 1
  try send pushpacket Packet { 42, copy "ok" }
  let data = try recv packets
  assert data.body.len == 2 && data.body[0] == 111
  print "typed queues: " data.id "\n"
}
