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
const CHOOSE u32 = 37
const FORGET u32 = 39
const WATCH u32 = 64
const INIT_STAGE_IF u32 = 1
const ROOT u32 = 112
const INSTALLATION u32 = 128
const UNSAVED str = "It runs, but it could not be saved whole. A program that it starts later can be gone by then. The console says why."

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
    if n == 232 then return Request { }
    std.blit q.name[0..n] b[40..40 + n]
  } else if kind == FORGET then {
    let target = try decode Target b
    if target.reserved != 0 || target.incarnation == 0 then return Request { }
    q.kind = INIT_FORGET
    q.cell = u64 target.cell
    q.incarnation = target.incarnation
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
    std.blit q.secondHash b[32..64]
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
  } else if kind == STAGE_SOURCE || kind == CHOOSE then {
    q.kind = if kind == CHOOSE then INIT_CHOOSE else INIT_STAGE_SOURCE
    std.blit q.hash b[0..32]
    if b.len == 64 then {
      if kind == STAGE_SOURCE then q.flags = INIT_STAGE_IF
      std.blit q.secondHash b[32..64]
    }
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

-- The all-zero digest denotes no suggestion in INSTALLATION.
fn empty b str -> bool = {
  for v in b { if v != 0 then return false }
  true
}

-- Only the gateway may set init's preview bit, after checking a Home
-- draft or its files. A preview takes no application pin.
-- One suggestion per Home link. Check eligibility with init without
-- disclosing the slots or passing a selection from Home to init.
fn serve state ref gateway.State, out ref Output, kind u32, b str -> bool = {
  use std.gateway
  let propose = kind == u32 gateway.MsgPropose && out.homeGeneration != 0
  let start = kind == u32 gateway.MsgStart
  let prefix = if out.homeGeneration != 0 && b.len == 48 + source.HEADER then 48 else 272
  let link = start && (b.len == prefix + source.HEADER || source.selection b)
  let size = if link then prefix else b.len
  let ok = if propose then size == 32 else if start then link || size == 272 else if kind == u32 gateway.MsgBinaries then size == 0 else match kind {
    PUSH => size > 16
    PIN => size == 280
    UNPIN => size > 0 && size <= 240
    COLLECT => size == 0
    STAGE => size == 1088
    ACTIVATE => size == 0 || size == 32 || size == 36
    GOOD => size == 0
    ROOTS => size == 0
    RETIRE => size > 0 && size < 232
    STAGE_SOURCE => size == 32 || size == 64
    CHOOSE => size == 64
    FORGET => size == 16 && out.homeGeneration == 0
    _ => return false
  }
  if !ok then {
    bad out kind (u32 size) gateway.ErrorSize
    return true
  }
  var q = if propose then Request { kind = INIT_ROOTS } else request kind b[0..size]
  if q.kind == 0 || propose && empty b || start && (q.flags & (INIT_START_PREVIEW | INIT_START_LINKED) != 0 || out.homeGeneration != 0 && q.flags & WATCH != 0) then {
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
  let test = start && bounded.of q
  if test then bounded.stop state out
  let r = ask state out q (if kind == PUSH then b else "")
  var result = r.result
  if propose && result >= 0 then {
    result = INVALID
    if let obj = takeReply (ref state.service.listing) then {
      if r.result == 3 && load u32 obj.bytes 0 == 0 && out.homeGeneration == home.generation then {
        std.blit home.proposal b
        result = 0
      }
      state.service.listing.ready = Some obj
    }
  } else if kind == PUSH && (result == 0 || result == 1) then {
    emit out (u32 gateway.MsgBinary) (encode gateway.Binary { hash = r.hash, size = load u64 b 0 })
  } else if kind == u32 gateway.MsgStart && result >= 0 then {
    let made = Target { cell = u32 result, incarnation = r.incarnation }
    if test then bounded.began made (out.homeGeneration == home.generation)
    if out.homeGeneration == home.generation && bounded.windowed q then bounded.show made
    emit out (u32 gateway.MsgStarted) (encode made)
    if r.flags & INIT_REPLY_UNSAVED != 0 then emit out (u32 gateway.MsgSourceErr) UNSAVED
  } else if kind == u32 gateway.MsgBinaries || kind == STAGE || kind == ROOTS || kind == STAGE_SOURCE then result = rows (ref state.service) out kind result
  if kind == ROOTS && result == 3 then {
    var info = arr 48 byte
    std.blit info[0..16] (std.instance.identity ())
    std.blit info[16..48] home.proposal
    emit out INSTALLATION info
  }
  done out kind result
  true
}
