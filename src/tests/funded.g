type Grants = rec
  assets opt cap Memory,
  heap opt cap Space,
  data opt cap Space,
  reader opt rchan wchan int

type Running = rec
  index int,
  incarnation u64,
  owner cell,
  requests wchan wchan int

const BUDGET int = 64 * 1024 * 1024

-- Let Bedrock refuse the unaligned budget after preparing the reader.
fn launch authority ref cap Instance, label str, binary ref cap Memory, size int, expected int -> Running = {
  use std.instance
  let opened, heap, data = instance.spaces authority label
  assert opened == 0
  let tx, rx = channel wchan int 1
  let reply, result = channel int
  try send tx reply
  var grants = Grants { None, heap, data, Some rx }
  let bad, zero, absent = instance.start authority label binary size grants.assets 1 grants.heap grants.data grants.reader
  assert bad == -1 && zero == 0
  if absent then panic "refused start returned a Cell"
  let index, incarnation, owner = instance.start authority label binary size grants.assets BUDGET grants.heap grants.data grants.reader
  assert index >= 0 && incarnation != 0
  if grants.heap then panic "heap retained"
  if grants.data then panic "store retained"
  if grants.reader then panic "boot retained"
  let actual = try recv result
  assert actual == expected
  var info = arr 256 byte
  assert instance.inspect authority instance.CELLS (u64 index) 0 info == 1
  assert load u32 info 0 == u32 index && load u64 info 32 == incarnation
  assert load u32 info 232 == u32 index && load u64 info 248 == u64 BUDGET
  print label " visit " actual " slot " index " incarnation " incarnation "\n"
  Running { index, incarnation, try owner, tx }
}

-- A live writer refuses replacement. Recover a queued gift locally.
fn conflict authority ref cap Instance, binary ref cap Memory, size int = {
  let opened, heap, data = std.instance.spaces authority "#system.home"
  assert opened == 0
  let tx, rx = channel wchan int 1
  let reply, result = channel int 1
  try send tx reply
  var grants = Grants { None, heap, data, Some rx }
  let busy, _, _ = std.instance.start authority "#system.home" binary size grants.assets BUDGET grants.heap grants.data grants.reader
  assert busy == -7
  if let reader = grants.reader then {
    let recovered = try recv reader
    try send recovered 42
    assert try recv result == 42
  } else panic "lost reader"
}

fn stop authority ref cap Instance, events rchan std.instance.Boot, running Running, count int = {
  assert std.instance.stop authority running.index running.incarnation == 0
  var matched = false
  for _ in 0..count {
    let exit = try recv events
    assert exit.kind == 5 && exit.code == -1
    if exit.index == u32 running.index then {
      assert exit.incarnation == u32 running.incarnation
      matched = true
    }
  }
  assert matched
}

-- The second run supplies the UDP endpoint beside INSTANCE, four ports
-- and a GPU ring. Receive every grant before the test line's binaries.
fn port events rchan std.instance.Boot, kind u32 = {
  var grant = try recv events
  assert grant.kind == kind
  var handle = if let h = grant.port then h else panic "missing port"
  let _ = try std.mailbox.duplicate handle
}

fn initial events rchan std.instance.Boot -> cap Instance = {
  var screen = try recv events
  assert screen.kind == 1
  if let h = screen.display then drop h else panic "missing Display"
  for flag in 0..2 {
    var input = try recv events
    assert input.kind == 4 && input.flags == u32 flag
    if let h = input.input then drop h else panic "missing Input"
  }
  var notice = try recv events
  if notice.kind == 23 then {
    if let h = notice.memory then drop h else panic "missing public catalog"
    notice = try recv events
  }
  assert notice.kind == 7
  if let udp = notice.port then {
    var socket = udp
    let _ = try std.mailbox.duplicate socket
    var device = try recv events
    assert device.kind == 18
    if let h = device.clipboard then drop h else panic "missing Clipboard"
    port (clone events) 6
    port (clone events) 9
    port (clone events) 26
    var ring = try recv events
    assert ring.kind == 14
    if let h = ring.memory then drop h else panic "missing GPU ring"
    port (clone events) 15
    let mount = try recv events
    assert mount.kind == 20
    print "Instance with UDP and ports\n"
  } else print "Instance alone\n"
  var words = try recv events
  assert words.kind == 11 && words.code == 2
  if let h = words.space then drop h else panic "missing boot Space"
  if let handle = notice.instance then handle else panic "missing Instance"
}

fn main = {
  let _, events = endpoint std.instance.Boot
  var authority = initial (clone events)
  var a = try recv events
  var b = try recv events
  assert a.kind == 12 && b.kind == 12 && a.index == 0 && b.index == 1
  var parent = if let handle = a.memory then handle else panic "missing boot grant"
  var counter = if let handle = b.memory then handle else panic "missing boot grant"
  let first = launch authority "#system" parent a.code 1
  stop authority (clone events) first 2
  let app = launch authority "#system.home" counter b.code 1
  conflict authority counter b.code
  let old = app.incarnation
  let slot = app.index
  stop authority (clone events) app 1
  let next = launch authority "#system.home" counter b.code 2
  assert slot == next.index && old != next.incarnation
  assert std.instance.stop authority slot 0 == -1
  assert std.instance.stop authority slot old == -1
  let reply, result = channel int
  try send next.requests reply
  assert try recv result == 2
  stop authority (clone events) next 1
  let other = launch authority "other" counter b.code 1
  stop authority (clone events) other 1
  let again = launch authority "#system" parent a.code 2
  stop authority (clone events) again 2
  print "funded starts passed\n"
}
