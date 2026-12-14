-- Init's boot message as received by the gateway. The port, init and
-- Source are each a duplex Channel. Home receives two directional ends.
type Boot = rec
  kind u32,
  cell u32,
  code int,
  flags u32,
  incarnation u32,
  path arr 232 byte,
  instance opt cap Instance,
  input opt cap Input,
  tree opt cap Memory,
  tx opt wchan arr byte,
  rx opt cap Mailbox,
  port opt cap Mailbox,
  pad arr 32 byte,
  fullinc u64

const RECORD_MAX int = 0x100000
const FULL int = -5
const AP_SETUP u32 = 33
const AP_SELECT u32 = 34
const BOOT_AP_SETUP u32 = 28
const EXITED u32 = 106
const PACKET_MAX int = 8 + RECORD_MAX

global packet arr PACKET_MAX byte
global have int
global skip int
global records int
global errors int

-- Zero routes to the operator. A Home reply belongs to the generation that asked.
type Output = rec channel opt wchan arr byte, homeGeneration int

fn min a int, b int -> int = if a < b then a else b

fn blit dst view byte, src str = {
  assert dst.len == src.len
  for i in 0..src.len { dst[i] = src[i] }
}

-- Run the nonblocking path until a piece does not fit. Return the
-- next offset and, only on FULL, the piece to send before continuing.
-- The first eight bytes of a record precede payload[0].
-- Bedrock holds the lock across these equal-size writes. Once one
-- fails to fit, the rest cannot pass it. A short tail goes separately.
fn submit tx ref wchan arr byte, kind u32, payload str, start int -> int, opt arr byte = {
  var pos = start
  if pos == -8 then {
    var chunk = arr 4000 byte
    store chunk 0 kind
    store chunk 4 (u32 payload.len)
    pos = min 3992 payload.len
    blit chunk[8..8 + pos] payload[0..pos]
    let result = std.mailbox.submit tx chunk[0..8 + pos]
    if result == FULL then return pos, Some (copy chunk[0..8 + pos])
    assert result == 0
  }
  var results = arr 16 int
  while payload.len - pos >= 8000 {
    let count = min 16 ((payload.len - pos) / 4000)
    let end = pos + count * 4000
    assert std.mailbox.submit_many tx payload[pos..end] 4000 results[0..count]
    for i in 0..count {
      if results[i] != 0 then {
        for j in i..count { assert results[j] == FULL }
        return pos + 4000, Some (copy payload[pos..pos + 4000])
      }
      pos = pos + 4000
    }
  }
  while pos < payload.len {
    let end = min (pos + 4000) payload.len
    let result = std.mailbox.submit tx payload[pos..end]
    if result == FULL then return end, Some (copy payload[pos..end])
    assert result == 0
    pos = end
  }
  pos, None
}

fn operator out ref Output -> opt wchan arr byte = {
  if let tx = out.channel then {
    let writer = clone tx
    out.channel = Some tx
    return Some writer
  }
  None
}

fn emit out ref Output, kind u32, payload str = {
  if out.homeGeneration != 0 then {
    if out.homeGeneration == home.generation then home.put kind payload
    return
  }
  if let tx = out.channel then {
    var writer = tx
    var pos = -8
    while pos < payload.len {
      let next, refused = submit writer kind payload pos
      if let bytes = refused then try send writer bytes
      pos = next
    }
    out.channel = Some writer
  }
}

fn bad out ref Output, kind u32, size u32, reason std.gateway.ErrorReason = {
  errors = errors + 1
  emit out (u32 std.gateway.MsgError) (encode std.gateway.Error { kind, size, reason, 0 })
}

fn done out ref Output, kind u32, result int = emit out (u32 std.gateway.MsgDone) (encode std.gateway.Done { kind, 0, result })

fn record state ref State, out ref Output, kind u32, payload str = {
  use std.gateway
  records = records + 1
  if out.homeGeneration == 0 && kind == 8 && payload.len == 0 then {
    print "gateway: halt: " records " records processed, " errors " errors"
    inspect.report ()
    print "\n"
  }
  if out.homeGeneration == 0 && home.port out kind payload then return
  if inspect.handle (ref state.inspect) out kind payload then return
  if service.handle state out kind payload then return
  if kind == AP_SETUP || kind == AP_SELECT then {
    if payload.len > 4000 then bad out kind (u32 payload.len) gateway.ErrorSize else done out kind (provision.apply (ref state.ap) (kind == AP_SELECT) payload)
    return
  }
  if kind == u32 gateway.MsgPing then {
    if payload.len != 8 then bad out kind (u32 payload.len) gateway.ErrorSize else emit out (u32 gateway.MsgPong) payload
  } else bad out kind (u32 payload.len) gateway.ErrorType
}

-- Host writes form one stream. A refused oversized record gets its error
-- as soon as its header arrives, then exactly its payload is discarded.
fn feed state ref State, tx ref Output, chunk str = {
  var pos = 0
  loop {
    if pos >= chunk.len then break
    if home.relaying () then home.cancel ()
    if skip > 0 then {
      let n = min skip (chunk.len - pos)
      pos = pos + n
      skip = skip - n
    } else {
      let want = if have < 8 then 8 else 8 + int (load u32 packet 4)
      let n = min (want - have) (chunk.len - pos)
      blit packet[have..have + n] chunk[pos..pos + n]
      have = have + n
      pos = pos + n
      if have >= 8 then {
        let kind = load u32 packet 0
        let size = load u32 packet 4
        if int size > RECORD_MAX then {
          bad tx kind size std.gateway.ErrorSize
          have = 0
          skip = int size
        } else if have == 8 + int size then {
          record state tx kind packet[8..have]
          have = 0
        }
      }
    }
  }
}

-- Init grants a Mailbox, which retains even a burst of full requests
-- already delivered at handoff. The desktop root sends a typed channel.
type HomeInputs = rec remote opt rchan arr byte, local opt rchan std.scene.Msg

type State = rec
  inspect inspect.State,
  service service.State,
  boots opt rchan Boot,
  input opt rchan arr byte,
  ap provision.State,
  homeTx opt wchan arr byte,
  homeRx HomeInputs,
  writer opt task int,
  written opt rchan bool,
  busy bool,
  homeCell u32,
  sourceCell int

type Exited = rec
  cell u32,
  flags u32,
  code int,
  path arr 232 byte,
  incarnation u64

fn closehome state ref State, port ref Output = {
  home.close port
  state.homeTx = None
  state.homeRx = HomeInputs { }
  state.written = None
  state.busy = false
  state.writer = None
}

fn attach state ref State, writer wchan T = {
  let output, messages = channel arr byte 1
  state.homeTx = Some output
  let ack, written = channel bool 1
  state.written = Some written
  state.writer = Some (spawn coro writehome writer messages ack)
  home.attach ()
}

fn event state ref State, b ref Boot, port ref Output = {
  if b.kind == u32 BootClient then {
    if home.active then panic "gateway: invalid Home grant"
    if let tx = b.tx then {
      if let reader = b.rx then {
        state.homeCell = b.cell
        let _, rx = std.mailbox.open reader
        state.homeRx.remote = Some rx
        attach state tx
      } else panic "gateway: missing Home reader"
    } else panic "gateway: missing Home writer"
  } else if b.kind == u32 BootExited then {
    emit port EXITED (encode Exited { b.cell, b.flags & 3, b.code, b.path, b.fullinc })
    home.cells ()
    if home.active && state.homeCell == b.cell then closehome state port
    if state.sourceCell == int b.cell then {
      state.service.sourceTx = None
      state.service.sourceRx = None
      state.sourceCell = -1
      home.share ()
    }
  } else panic "gateway: unexpected boot message"
}

fn servehome state ref State, port ref Output, msg str = {
  if home.active then {
    var out = Output { channel = operator port, homeGeneration = home.generation }
    if let bytes = home.request msg port out then record state out (load u32 bytes 0) bytes[8..bytes.len]
  }
}

-- One outstanding message per Home link. Replacing the link also
-- replaces the acknowledgement channel, so a late reply cannot cross it.
fn writehome tx wchan T, input rchan arr byte, ack wchan bool -> int = {
  for bytes in input {
    let ok = send tx bytes
    if !send ack ok || !ok then return 0
  }
  0
}

-- Each port message holds at most 4,000 bytes. Earlier messages in
-- this batch cannot finish the record, even if Home takes a turn.
fn run state ref State, port ref Output, reader opt rchan arr byte = {
  var paused = HomeInputs { }
  state.input = reader
  loop {
    let left = if have >= 8 then 8 + int (load u32 packet 4) - have else skip
    if left >= 8000 then if let rx = state.input then {
      var stream = rx
      let _ = std.mailbox.prefetch stream (min 16 (left / 4000))
      state.input = Some stream
    }
    if let tx = state.homeTx then {
      if !state.busy then {
        home.tell ()
        if let bytes = home.next () then {
          try send tx bytes
          state.busy = true
        }
      }
      state.homeTx = Some tx
      if !state.busy && home.ready () then {
        if let msg = home.stashed () then {
          servehome state port msg
          continue
        }
      }
    }
    let active = !state.busy && home.ready () || home.relaying ()
    select {
      recv state.boots msg => {
        var b = try msg
        event state b port
      }
      recv state.written result => if let sent = result then {
        state.busy = false
        if !sent then closehome state port
      } else closehome state port
      recv state.service.sourceRx reply => if let notice = reply then service.idle notice else {
        state.service.sourceRx = None
        state.service.sourceTx = None
        home.share ()
      }
      recv (if active then ref state.homeRx else ref paused).remote msg => {
        if let bytes = msg then servehome state port bytes else closehome state port
      }
      recv (if active then ref state.homeRx else ref paused).local msg => {
        if let bytes = msg then servehome state port bytes else closehome state port
      }
      recv state.input bytes => if let data = bytes then feed state port data else return
    }
  }
}

-- The root supplies the Home link and a read clone of the scene.
-- Init sends Operator directly to the chosen reader, without delegation.
type Operator = rec
  instance opt cap Instance,
  input opt cap Input,
  port opt cap Mailbox,
  halt opt wchan service.Request

type Desktop = rec
  grants rchan Operator,
  service rchan opt cap Mailbox,
  tx opt wchan std.scene.Msg,
  rx opt rchan std.scene.Msg,
  tree opt cap Memory,
  ready wchan int

fn sourceport state ref State, device cap Mailbox = {
  let tx, rx = std.mailbox.packets device
  var checked = rx
  assert std.mailbox.valid checked
  state.service.sourceTx = Some tx
  state.service.sourceRx = Some checked
}

fn desktop = {
  let _, boot = endpoint Desktop
  var link = try recv boot
  var grants = try recv link.grants
  var state = State { sourceCell = -1 }
  sourceport state (try try recv link.service)
  state.inspect.instance = grants.instance
  if let t = link.tree then inspect.attach (ref state.inspect) t else panic "gateway: no tree"
  if let writer = link.tx then {
    if let reader = link.rx then {
      state.homeRx.local = Some reader
      attach state writer
    } else panic "gateway: missing Home reader"
  } else panic "gateway: missing Home writer"
  if let device = grants.port then {
    state.inspect.input = grants.input
    state.service.halt = grants.halt
    let tx, rx = std.mailbox.open device
    var port = Output { channel = Some tx }
    try send link.ready 1
    run state port (Some rx)
  } else {
    var port = Output { }
    try send link.ready 1
    run state port None
  }
}

-- Init grants the services before the operator port starts the event loop.
fn main = {
  let _, initial = endpoint Boot
  var boots = initial
  assert std.mailbox.padded boots 384 (u32 BootExited)
  var state = State { sourceCell = -1, boots = Some (clone boots) }
  for msg in boots {
    var b = msg
    match b.kind {
      7 => state.inspect.instance = b.instance
      4 => state.inspect.input = b.input
      8 => { if let mem = b.tree then inspect.attach (ref state.inspect) mem }
      BOOT_AP_SETUP => state.ap.writer = b.tx
      13 => {
        if let device = b.port then {
          let tx, rx = std.mailbox.packets device
          var checked = rx
          assert std.mailbox.valid checked
          state.service.initTx = Some tx
          state.service.initRx = Some checked
        } else panic "gateway: missing init grant"
      }
      16 => {
        if let device = b.port then {
          sourceport state device
        } else panic "gateway: missing Source grant"
        state.sourceCell = int b.cell
      }
      6 => {
        if let device = b.port then {
          let tx, rx = std.mailbox.open device
          var port = Output { channel = Some tx }
          run state port (Some rx)
          return
        }
        panic "gateway: missing agent port"
      }
      _ => panic "gateway: unexpected initial grant"
    }
  }
}
