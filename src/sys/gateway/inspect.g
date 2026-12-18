-- Read access to the Instance and the compositor's published tree. The
-- captured shot never aliases the next frame the compositor may draw.
type Mapping = rec mem cap Memory, bytes view byte in mem

type State = rec instance opt cap Instance, input opt cap Input, tree opt Mapping

-- Operator-only requests and replies from cell/agent.h.
const INPUT u32 = 2

const SHOT u32 = 20
const SHOT_TAKEN u32 = 113
const PIXELS u32 = 114
const XRGB8888 u32 = 1
const RGBA16F u32 = 2
const INVALID int = -1
const BUSY int = -7
const SHOT_MAX int = 0x2000000
const SHOT_BUFFER int = 32 + SHOT_MAX

-- All Bedrock buffers are in cell RAM. Only the pages written for a
-- particular capture need to be resident.
global page arr 16384 byte

global snapshot arr std.scene.host.PICTURE byte
global shot arr SHOT_BUFFER byte

type Rect = rec
  x u16,
  y u16,
  w u16,
  h u16

type Display = rec
  w u32,
  h u32,
  frame u64,
  reserved arr 2 u64

type Taken = rec
  display Display,
  rect Rect,
  latest u64,
  format u32,
  reserved u32

global calls int
global minimum int
global maximum int
global ticks int

fn attach state ref State, mem cap Memory = {
  if memsize mem < std.scene.host.TREE_SIZE then panic "gateway: short tree object"
  let bytes = try map mem
  state.tree = Some Mapping { mem, bytes }
}

fn report = {
  if calls == 0 then return
  let per = cpuHz () / 1000000
  print "; INSTANCE_INSPECT min " (minimum / per) ", mean " (ticks / calls / per) ", max " (maximum / per) " us over " calls
}

fn inspect state ref State, what u32, which u64, offset u64, bytes view byte -> int = {
  var result = INVALID
  if let grant = state.instance then {
    var device = grant
    let before = cpuTicks ()
    result = std.instance.inspect device what which offset bytes
    let elapsed = cpuTicks () - before
    if calls == 0 || elapsed < minimum then minimum = elapsed
    if elapsed > maximum then maximum = elapsed
    calls = calls + 1
    ticks = ticks + elapsed
    state.instance = Some device
  }
  result
}

-- The last index or slot, rather than the number of records, advances
-- past holes in the table. A Space's index follows its flags.
fn listing state ref State, out ref Output, kind u32, which u64 = {
  use std.gateway std.instance
  var selector = instance.CELLS
  var reply = u32 gateway.MsgCell
  var stride = 256
  var index = 0
  if kind == u32 gateway.MsgCaps then {
    selector = instance.CAPS
    reply = u32 gateway.MsgCap
    stride = 48
  } else if kind == u32 gateway.MsgSpaces then {
    selector = instance.SPACES
    reply = u32 gateway.MsgSpace
    stride = 64
    index = 36
  }
  let live = selector == instance.CELLS && out.homeGeneration != 0
  var arm = if live then which else u64 0
  var next = u64 0
  var total = 0
  loop {
    if next > 0xffffffff then break
    let n = if selector == instance.CAPS then inspect state selector which next page else inspect state selector next arm page
    arm = 0
    if n <= 0 then {
      if n < 0 then total = n
      break
    }
    assert n <= page.len / stride
    for i in 0..n {
      let row = page[i * stride..(i + 1) * stride]
      if live then {
        let status = load u32 row 4
        if status == u32 gateway.Free || status == u32 gateway.Exited then continue
      }
      emit out reply row
      total = total + 1
    }
    next = u64 (load u32 page ((n - 1) * stride + index)) + 1
  }
  done out kind total
}

-- Read the header before the nodes and verify both the trailer and the
-- live frame after the copy. A zero frame while writing is retriable.
fn snap tree str -> int = {
  use std.scene.host
  var unwritten = 0
  for _ in 0..3 {
    std.blit snapshot[0..host.TREE_HEADER_BYTES] tree[0..host.TREE_HEADER_BYTES]
    std.atomic.fence ()
    let frame = load u64 snapshot 0
    if frame == 0 then {
      unwritten = unwritten + 1
      continue
    }
    let count = int (load u32 snapshot 8)
    if count > host.TREE_NODES_MAX then continue
    let end = host.TREE_HEADER_BYTES + count * host.TREE_NODE_BYTES
    std.blit snapshot[host.TREE_HEADER_BYTES..end + 8] tree[host.TREE_HEADER_BYTES..end + 8]
    std.atomic.fence ()
    if load u64 snapshot end == frame && std.atomic.load u64 tree 0 == frame then return count
  }
  if unwritten == 3 && load u32 snapshot 16 == 0 then {
    for i in 0..host.TREE_HEADER_BYTES { snapshot[i] = 0 }
    return 0
  }
  FULL
}

fn treeanswer state ref State, out ref Output, kind u32 = {
  var n = INVALID
  if let tree = state.tree then {
    n = snap tree.bytes
    state.tree = Some tree
  }
  if n >= 0 then {
    use std.scene.host
    emit out (u32 std.gateway.MsgTreeHeader) snapshot[0..host.TREE_HEADER_BYTES]
    for i in 0..n {
      let start = host.TREE_HEADER_BYTES + i * host.TREE_NODE_BYTES
      emit out (u32 std.gateway.MsgNode) snapshot[start..start + host.TREE_NODE_BYTES]
    }
  }
  done out kind n
}

fn whole rect Rect -> bool = rect.x == 0 && rect.y == 0 && rect.w == 0 && rect.h == 0

fn display state ref State, rect Rect, taken ref Taken -> int = {
  let status = inspect state std.instance.DISPLAY 0 0 shot[0..32]
  if status != 0 then return status
  var r = rect
  if whole r then {
    let w = load u32 shot 0
    let h = load u32 shot 4
    if w > 65535 || h > 65535 then return FULL
    r.w = u16 w
    r.h = u16 h
  }
  let pixels = int r.w * int r.h
  if pixels > 0x400000 then return FULL
  let area = u64 r.x | u64 r.y << 16 | u64 r.w << 32 | u64 r.h << 48
  let n = inspect state std.instance.DISPLAY area 0 shot[0..32 + pixels * 4]
  if n >= 0 then {
    r.h = u16 n
    let d = try decode Display shot[0..32]
    taken = Taken { display = d, rect = r, latest = d.frame, format = XRGB8888 }
  }
  n
}

fn picture tree str, rect Rect, taken ref Taken -> int = {
  for _ in 0..3 {
    use std.scene.host std.atomic
    let p = try decode host.Picture tree[host.PICTURE..host.PICTURE + host.PICTURE_HEADER_BYTES]
    atomic.fence ()
    if p.frame == 0 then continue
    if p.w == 0 || p.h == 0 || p.w > 65535 || p.h > 65535 || int p.pitch < int p.w * 8 || int p.pitch * int p.h > host.PICTURE_MAX then return INVALID
    var r = rect
    if whole r then r = Rect { w = u16 p.w, h = u16 p.h }
    let endx = int r.x + int r.w
    let endy = int r.y + int r.h
    if r.w == 0 || r.h == 0 then return INVALID
    if endx > int p.w || endy > int p.h then {
      let latest = atomic.load u64 tree 0
      if endx <= int (load u32 tree 16) && endy <= int (load u32 tree 20) && (latest == 0 || latest > p.frame) then return BUSY
      return INVALID
    }
    let row = int r.w * 8
    if row * int r.h > SHOT_MAX then return FULL
    let start = host.PICTURE_ROWS + int r.y * int p.pitch + int r.x * 8
    for i in 0..int r.h {
      let offset = start + i * int p.pitch
      std.blit shot[32 + i * row..32 + (i + 1) * row] tree[offset..offset + row]
    }
    atomic.fence ()
    if atomic.load u64 tree host.PICTURE == p.frame then {
      taken = Taken { display = Display { w = p.w, h = p.h, frame = p.frame }, rect = r, latest = atomic.load u64 tree 0, format = RGBA16F }
      return int r.h
    }
  }
  BUSY
}

-- Capture is complete before any send can park. Only this turn
-- uses shot, so all records describe the same frame.
fn capture state ref State, out ref Output, kind u32, rect Rect = {
  var taken = Taken { }
  var n = INVALID
  if let tree = state.tree then {
    if std.atomic.load u32 tree.bytes (std.scene.host.PICTURE + 8) != 0 then {
      n = picture tree.bytes rect taken
    } else {
      n = display state rect taken
      std.atomic.fence ()
      if std.atomic.load u32 tree.bytes (std.scene.host.PICTURE + 8) != 0 then n = BUSY
    }
    state.tree = Some tree
  } else n = display state rect taken
  if n >= 0 then emit out SHOT_TAKEN (encode taken)
  if n > 0 then {
    let row = int taken.rect.w * (if taken.format == RGBA16F then 8 else 4)
    let step = RECORD_MAX / row
    var first = 0
    while first < n {
      let end = min (first + step) n
      emit out PIXELS shot[32 + first * row..32 + end * row]
      first = end
    }
  }
  done out kind n
}

fn handle state ref State, out ref Output, kind u32, payload str -> bool = {
  use std.gateway std.instance
  let n = payload.len
  if kind == INPUT then {
    if n == 0 || n % 240 != 0 || n / 240 > 64 then bad out kind (u32 n) gateway.ErrorSize else {
      var result = INVALID
      if let grant = state.input then {
        var input = grant
        result = std.input.write input payload
        state.input = Some input
      }
      done out kind result
    }
  } else if kind == u32 gateway.MsgCells then {
    if n == 0 then {
      listing state out kind instance.ARM_CELLS
    } else if out.homeGeneration != 0 && n == 4 && load u32 payload 0 == u32 instance.ARM_CLIENTS then {
      listing state out kind instance.ARM_CLIENTS
    } else bad out kind (u32 n) gateway.ErrorSize
  } else if kind == u32 gateway.MsgSpaces then {
    if n == 0 then listing state out kind 0 else bad out kind (u32 n) gateway.ErrorSize
  } else if kind == u32 gateway.MsgCaps then {
    if n == 4 then listing state out kind (u64 (load u32 payload 0)) else bad out kind (u32 n) gateway.ErrorSize
  } else if kind == u32 gateway.MsgTree then {
    if n == 0 then treeanswer state out kind else bad out kind (u32 n) gateway.ErrorSize
  } else if kind == SHOT then {
    if n == 8 then capture state out kind (try decode Rect payload) else bad out kind (u32 n) gateway.ErrorSize
  } else if kind == u32 gateway.MsgLog then {
    if n != 16 then bad out kind (u32 n) gateway.ErrorSize else {
      let result = if load u32 payload 4 != 0 then INVALID else inspect state instance.LOG (u64 (load u32 payload 0)) (load u64 payload 8) page
      if result >= 0 then emit out (u32 gateway.MsgLogData) page[0..result]
      done out kind result
    }
  } else return false
  true
}
