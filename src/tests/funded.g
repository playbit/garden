-- Eight live fields fit. A ninth must unwind the first seven clones.
type Input = rec
  a wchan int,
  b wchan int,
  c wchan int,
  d wchan int,
  e wchan int,
  f wchan int,
  g wchan int,
  requests rchan wchan int,
  extra opt wchan int,
  code int

fn prepare requests rchan wchan int, probe wchan int -> Input = Input { clone probe, clone probe, clone probe, clone probe, clone probe, clone probe, clone probe, requests, Some probe, 17 }

type Grants = rec
  assets opt cap Memory,
  heap opt cap Space,
  data opt cap Space,
  reader opt Input

type Wrong = rec reader opt rchan int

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
  let probe, eof = channel int
  var grants = Grants { None, heap, data, Some (prepare rx probe) }
  let other, input = channel int 1
  try send other 73
  var wrong = Wrong { Some input }
  let mismatch, _, _ = instance.start authority label binary size grants.assets BUDGET grants.heap grants.data wrong.reader
  assert mismatch == -1
  if let r = wrong.reader then assert try recv r == 73 else panic "lost mismatched reader"
  let over, _, _ = instance.start authority label binary size grants.assets BUDGET grants.heap grants.data grants.reader
  assert over == -1
  var reduced = if let taken = grants.reader then taken else panic "lost grants"
  reduced.extra = None
  grants.reader = Some reduced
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
  if let _ = recv eof then panic "unexpected probe"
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
  let probe, eof = channel int
  var grants = Grants { None, heap, data, Some (prepare rx probe) }
  var reduced = if let taken = grants.reader then taken else panic "lost grants"
  reduced.extra = None
  grants.reader = Some reduced
  let busy, _, _ = std.instance.start authority "#system.home" binary size grants.assets BUDGET grants.heap grants.data grants.reader
  assert busy == -7
  if let reader = grants.reader then {
    let recovered = try recv reader.requests
    try send recovered 42
    assert try recv result == 42
  } else panic "lost reader"
  if let _ = recv eof then panic "unexpected probe"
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
  if let h = grant.port then drop h else panic "missing port"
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
    drop udp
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
  assert words.kind == 11 && words.code == 5
  if let h = words.space then drop h else panic "missing boot Space"
  if let handle = notice.instance then handle else panic "missing Instance"
}

-- Exercise the same empty and variable-sized entries as tests.entry.
fn independent authority ref cap Instance, events rchan std.instance.Boot, incoming std.instance.Boot, empty bool = {
  use std.instance
  var image = incoming
  assert image.kind == 12
  var binary = if let handle = image.memory then handle else panic "missing image"
  let status, heap, data = instance.spaces authority "input"
  assert status == 0
  var grants = Grants { None, heap, data, None }
  let tx, rx = channel int 1
  var arg = Some entry_note.Note { entry_note.Route { "ready", tx }, "a longer message for the receiver" }
  if empty then {
    let bad, _, _ = instance.start authority "input" binary image.code grants.assets BUDGET grants.heap grants.data arg
    assert bad == -1
    if let note = arg then try send note.route.answer 1 else panic "argument lost"
    assert try recv rx == 1
    let slot, _, child = instance.start0 authority "input" binary image.code grants.assets BUDGET grants.heap grants.data
    assert slot >= 0
    let owner = try child
    assert try await owner == 0
  } else {
    let bad, _, _ = instance.start0 authority "input" binary image.code grants.assets BUDGET grants.heap grants.data
    assert bad == -1
    let slot, _, child = instance.start authority "input" binary image.code grants.assets BUDGET grants.heap grants.data arg
    assert slot >= 0
    let owner = try child
    if arg then panic "argument retained"
    assert try recv rx == 42
    assert try await owner == 0
  }
  let done = try recv events
  assert done.kind == 5 && done.code == 0
  if let _ = recv rx then panic "retained sender"
}

fn bytes authority ref cap Instance, events rchan std.instance.Boot, incoming std.instance.Boot = {
  var image = incoming
  var binary = if let handle = image.memory then handle else panic "missing image"
  for i in 0..2 {
    let status, heap, data = std.instance.spaces authority "bytes"
    assert status == 0
    var grants = Grants { None, heap, data, None }
    let excess = arr 4001 byte
    var input = Some (encode excess)
    let bad, _, _ = std.instance.start authority "bytes" binary image.code grants.assets BUDGET grants.heap grants.data input
    assert bad == -1
    if let retained = input then assert retained.len == 4001 else panic "lost bytes"
    input = if i == 0 then Some (encode (int 42)) else Some (copy "")
    let slot, _, child = std.instance.start authority "bytes" binary image.code grants.assets BUDGET grants.heap grants.data input
    assert slot >= 0
    if input then panic "retained bytes"
    let owner = try child
    let expected = if i == 0 then 0 else 42
    assert try await owner == expected
    let done = try recv events
    assert done.kind == 5 && done.code == expected
  }
}

fn main events rchan std.instance.Boot = {
  var authority = initial (clone events)
  var a = try recv events
  var b = try recv events
  assert a.kind == 12 && b.kind == 12 && a.index == 0 && b.index == 1
  var parent = if let handle = a.memory then handle else panic "missing boot grant"
  var counter = if let handle = b.memory then handle else panic "missing boot grant"
  let empty = try recv events
  let note = try recv events
  let data = try recv events
  bytes authority (clone events) data
  independent authority (clone events) empty true
  independent authority (clone events) note false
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
