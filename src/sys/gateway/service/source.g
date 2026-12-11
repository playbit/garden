-- Source service protocol (cell/source.h).
const TAKEN u32 = 99

const PART u32 = 100
const DONE u32 = 101
const LAST_OP u32 = 34
const FILE u32 = 117
const BASE u32 = 118
const HEADER int = 1376

-- Check each record from the reply object before using its header. The
-- payload belongs to Source until the requester takes it and we send TAKEN.
fn relay state ref State, out ref Output, n int -> bool = {
  if n == 0 then return true
  if n > TRANSFER_SIZE then return false
  if let obj = state.answers then {
    let ok = records out obj.bytes[0..n]
    state.answers = Some obj
    return ok
  }
  false
}

fn records out ref Output, b str -> bool = {
  var pos = 0
  while pos < b.len {
    if b.len - pos < 8 then return false
    let kind = load u32 b pos
    let size = int (load u32 b (pos + 4))
    if size > b.len - pos - 8 then return false
    if kind != u32 std.gateway.MsgSourceOut && kind != u32 std.gateway.MsgSourceErr && !(kind == FILE && size > 8) && !(kind == BASE && size == 32) then return false
    emit out kind b[pos + 8..pos + 8 + size]
    pos = pos + 8 + size
  }
  true
}

fn wrote op u32, payload str = {
  use std.gateway
  if op == u32 gateway.SourceMerge then home.source payload[120..192] else if op == u32 gateway.SourceCommit then home.source "" else if op == u32 gateway.SourceOpen || op >= u32 gateway.SourceAbort && op <= u32 gateway.SourceImport then home.source payload[48..120]
}

fn closed state ref State, out ref Output = {
  state.sourceTx = None
  state.sourceRx = None
  home.share ()
  done out (u32 std.gateway.MsgSource) CLOSED
}

fn serve state ref gateway.State, out ref Output, payload str = {
  use std.gateway
  if payload.len < HEADER || payload.len > TRANSFER_SIZE || int (load u32 payload 8) != payload.len - HEADER then {
    bad out (u32 gateway.MsgSource) (u32 payload.len) gateway.ErrorSize
    return
  }
  let op = load u32 payload 0
  if op == 0 || op > LAST_OP then {
    done out (u32 gateway.MsgSource) INVALID
    return
  }
  if let tx = state.service.sourceTx then {
    let status = submit (ref state.service) true (clone tx) payload[0..HEADER] payload[HEADER..payload.len]
    state.service.sourceTx = Some tx
    if status == CLOSED then {
      closed (ref state.service) out
      return
    }
    if status < 0 then {
      done out (u32 gateway.MsgSource) status
      return
    }
    if let rx = state.service.sourceRx then {
      let reader = clone rx
      state.service.sourceRx = Some rx
      if replies state out reader op payload then return
    }
    closed (ref state.service) out
    return
  }
  done out (u32 gateway.MsgSource) INVALID
}

fn replies state ref gateway.State, out ref Output, rx rchan std.mailbox.Packet, op u32, payload str -> bool = {
  var good = true
  loop {
    var packet = if let msg = waitreply state out (clone rx) true then msg else return false
    if packet.size == 4 then idle packet else {
      let r = try decode SourceReply packet.bytes[0..packet.size]
      if r.kind != PART && r.kind != DONE then panic "gateway: unexpected Source reply"
      if let mem = packet.gift then {
        if let held = state.service.answers then state.service.answers = Some held else state.service.answers = mapped mem
      }
      if good && !relay (ref state.service) out (int r.bytes) then {
        print "gateway: malformed Source records\n"
        good = false
      }
      if r.kind == DONE then {
        if out.homeGeneration == 0 && good && (r.status == 0 || r.status == 3) then wrote op payload
        done out (u32 std.gateway.MsgSource) (if good then r.status else INVALID)
        return true
      }
      var taken = arr HEADER byte
      store taken 0 TAKEN
      if let tx = state.service.sourceTx then {
        let ok = sendraw tx taken None
        state.service.sourceTx = Some tx
        if !ok then return false
      } else return false
    }
  }
}
