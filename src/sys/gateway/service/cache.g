-- Binary and boot-space operations on the agent port (cell/agent.h).
const PUSH u32 = 10

const PIN u32 = 12
const UNPIN u32 = 13
const COLLECT u32 = 15
const STAGE u32 = 16
const ACTIVATE u32 = 17
const GOOD u32 = 18
const ROOTS u32 = 19
const RETIRE u32 = 32
const STAGE_SOURCE u32 = 35
const ROOT u32 = 112

-- Rows in init's shared listing. Binary and pin records use the same
-- layout on both sides of the gateway.
fn binaryRows b str, out ref Output, result int -> int = {
  let count = int (load u32 b 0)
  let pins = int (load u32 b 4)
  let pinStart = 8 + 48 * count
  if count != result || pinStart + 280 * pins > TRANSFER_SIZE then return INVALID
  for i in 0..count {
    let pos = 8 + i * 48
    emit out (u32 std.gateway.MsgBinary) b[pos..pos + 48]
  }
  for i in 0..pins {
    let pos = pinStart + i * 280
    var pin = try decode std.gateway.Pin b[pos..pos + 280]
    pin.name[247] = 0
    emit out (u32 std.gateway.MsgPinned) (encode pin)
  }
  result
}

fn rootRows b str, out ref Output, result int, trial bool -> int = {
  let booted = load u32 b 0
  if booted > 3 || !trial && result != 3 then return INVALID
  let first = if trial then 2 else 0
  for i in first..3 {
    var root = arr 1288 byte
    store root 0 (u32 i)
    store root 4 (if u32 i == booted then u32 1 else u32 0)
    let start = 8 + i * 1280
    std.blit root[8..root.len] b[start..start + 1280]
    emit out ROOT root
  }
  result
}

fn rows state ref State, out ref Output, kind u32, result int -> int = {
  if result < 0 then return result
  if let obj = takeReply (ref state.listing) then {
    let answer = if kind == u32 std.gateway.MsgBinaries then binaryRows obj.bytes out result else rootRows obj.bytes out result (kind != ROOTS)
    state.listing.ready = Some obj
    return answer
  }
  INVALID
}

fn length b str -> int = {
  for i in 0..b.len { if b[i] == 0 then return i }
  b.len
}

fn request kind u32, b str -> Request = {
  var q = Request { }
  if kind == PUSH then {
    q.kind = INIT_PUSH
    q.size = u64 b.len
  } else if kind == u32 std.gateway.MsgStart then {
    q.kind = INIT_START
    std.blit q.hash b[0..32]
    if b.len == 48 then {
      q.cell = load u64 b 32
      q.incarnation = load u64 b 40
      return if q.incarnation == 0 then Request { } else q
    }
    q.flags = load u32 b 32
    q.size = u64 (load u32 b 36) << 20
    let n = length b[40..272]
    if n < 232 then std.blit q.name[0..n] b[40..40 + n]
  } else if kind == PIN then {
    q.kind = INIT_PIN
    std.blit q.hash b[0..32]
    let n = length b[32..280]
    if n <= 240 then std.blit q.name[0..n] b[32..32 + n]
  } else if kind == UNPIN || kind == RETIRE then {
    q.kind = if kind == UNPIN then INIT_UNPIN else INIT_RETIRE
    if length b == b.len then std.blit q.name[0..b.len] b
  } else if kind == STAGE then {
    q.kind = INIT_STAGE
    std.blit q.hash b[0..32]
    std.blit q.initHash b[32..64]
    let n = length b[64..1088]
    if n == 1024 then return Request { }
    std.blit q.name[0..n] b[64..64 + n]
  } else if kind == ACTIVATE then {
    if b.len == 0 then return Request { kind = INIT_HALT, flags = 1 }
    q.kind = INIT_ACTIVATE
    std.blit q.hash b[0..32]
    if b.len == 36 then {
      q.flags = load u32 b 32
      if q.flags != 1 then return Request { }
    }
  } else if kind == STAGE_SOURCE then {
    q.kind = INIT_STAGE_SOURCE
    std.blit q.hash b[0..32]
  } else {
    q.kind = if kind == u32 std.gateway.MsgBinaries then INIT_BINARIES else match kind {
      COLLECT => INIT_COLLECT
      GOOD => INIT_GOOD
      ROOTS => INIT_ROOTS
      _ => 0
    }
  }
  q
}

-- START pins app/<label>. A fresh preview has no subsequent start
-- under that label. Release only our own pin in the same turn.
-- Init already holds the running client as a collection root.
fn serve state ref gateway.State, out ref Output, kind u32, b str -> bool = {
  use std.gateway
  let start = kind == u32 gateway.MsgStart
  let prefix = if out.homeGeneration != 0 && b.len == 48 + source.HEADER then 48 else 272
  let link = start && b.len == prefix + source.HEADER
  let size = if link then prefix else b.len
  let ok = if start then link || size == 272 else if kind == u32 gateway.MsgBinaries then size == 0 else match kind {
    PUSH => size > 16
    PIN => size == 280
    UNPIN => size > 0 && size <= 240
    COLLECT => size == 0
    STAGE => size == 1088
    ACTIVATE => size == 0 || size == 32 || size == 36
    GOOD => size == 0
    ROOTS => size == 0
    RETIRE => size > 0 && size < 232
    STAGE_SOURCE => size == 32
    _ => return false
  }
  if !ok then {
    bad out kind (u32 size) gateway.ErrorSize
    return true
  }
  var q = request kind b[0..size]
  if q.kind == 0 || start && q.flags & INIT_START_PREVIEW != 0 then {
    done out kind INVALID
    return true
  }
  if link then {
    let status = source.link state out b[size..b.len] (ref q)
    if status != 0 then {
      done out kind status
      return true
    }
  }
  let r = ask state out q (if kind == PUSH then b else "")
  var result = r.result
  if kind == PUSH && (result == 0 || result == 1) then {
    emit out (u32 gateway.MsgBinary) (encode gateway.Binary { hash = r.hash, size = load u64 b 0 })
  } else if kind == u32 gateway.MsgStart && result >= 0 then {
    if link && load u32 b (prefix + 4) == source.DRAFT then {
      var release = Request { kind = INIT_UNPIN }
      let n = length q.name
      std.blit release.name[0..4] "app/"
      std.blit release.name[4..4 + n] q.name[0..n]
      let reply = ask state out release ""
      if reply.result < 0 then print "gateway: preview started but could not release its pin: " reply.result "\n"
    }
    emit out (u32 gateway.MsgStarted) (encode Target { cell = u32 result, incarnation = r.incarnation })
    home.cells ()
  } else if kind == u32 gateway.MsgBinaries || kind == STAGE || kind == ROOTS || kind == STAGE_SOURCE then result = rows (ref state.service) out kind result
  done out kind result
  true
}
