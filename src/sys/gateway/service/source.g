-- Source service protocol (cell/source.h).
const TAKEN u32 = 99

const PART u32 = 100
const DONE u32 = 101
const LAST_OP u32 = 36
const FILE u32 = 117
const BASE u32 = 118
const HEADER int = 1376
const DROP u32 = 25
const BUILD u32 = 30
const LINK u32 = 0x800
const DRAFT u32 = LINK | std.gateway.SOURCE_IF_SESSION
const DERIVE u32 = 35
const PIECES u32 = LINK | std.gateway.SOURCE_CHUNK

-- A START that carries the files to run, or the last piece of them.
fn selection b str -> bool = b.len > 272 + HEADER && load u32 b 272 == DERIVE && (load u32 b 276 == LINK || load u32 b 276 == PIECES)

-- An earlier piece of such files. Only a START derives and links them.
fn earlier payload str -> bool = {
  let n = payload.len - HEADER - std.gateway.PIECE
  load u32 payload 4 == PIECES && n > 0 && int (load u32 payload HEADER) + n < int (load u32 payload (HEADER + 4))
}

-- Check each record from the reply object before using its header. The
-- payload belongs to Source until the requester takes it and we send TAKEN.
fn relay state ref State, out ref Output, n int -> bool = {
  if n == 0 then return true
  if n > TRANSFER_SIZE then return false
  if let obj = takeReply (ref state.answers) then {
    let ok = records out obj.bytes[0..n]
    state.answers.ready = Some obj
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

fn closed state ref State -> SourceReply = {
  state.sourceTx = None
  state.sourceRx = None
  state.answers = ReplyMemory { }
  home.share ()
  SourceReply { status = CLOSED }
}

fn serve state ref gateway.State, out ref Output, payload str = {
  if payload.len < HEADER || payload.len > TRANSFER_SIZE || int (load u32 payload 8) != payload.len - HEADER then {
    bad out (u32 std.gateway.MsgSource) (u32 payload.len) std.gateway.ErrorSize
    return
  }
  let op = load u32 payload 0
  if op == 0 || op > LAST_OP || op == BUILD && load u32 payload 4 & LINK != 0 || op == DERIVE && load u32 payload 4 & LINK != 0 && !earlier payload then {
    done out (u32 std.gateway.MsgSource) INVALID
    return
  }
  let result = call state out payload
  let status = if op == DROP && result.status == 0 then release state out payload[120..184] else result.status
  done out (u32 std.gateway.MsgSource) status
}

-- Init's holds of a revision end when Source gives it up. Dropping one that
-- is absent also releases, since a restart can come between the two, and a
-- busy init refuses. A boot without init's management keeps the holds until
-- the same drop on one that has it.
fn release state ref gateway.State, out ref Output, revision str -> int = {
  let managed = if state.service.initTx then true else false
  if !managed then return 0
  var q = Request { kind = INIT_RELEASE }
  for i in 0..32 { q.hash[i] = byte (nibble revision[2 * i] * 16 + nibble revision[2 * i + 1]) }
  let answer = ask state out q ""
  answer.result
}

-- Source has checked the digits.
fn nibble c byte -> int = if c <= 57 then int c - 48 else int c - 87

-- A selected START owns the gateway turn through both operations. No
-- COLLECT can reach init between publishing the pair and starting it.
-- A selected runtime belongs only to an exact restart. New Home runs
-- are ordinary clients without service grants or a custom RAM share.
-- Never let a preview reuse the writer or data of an ordinary start.
-- Only a default link can have statically declared children.
-- Files that Home sends get a preview, as its draft does. They may be a
-- test's, which has no window and exactly the memory that a test gets.
fn link state ref gateway.State, out ref Output, payload str, q ref Request -> int = {
  let files = payload.len > HEADER && load u32 payload 0 == DERIVE
  if int (load u32 payload 8) != payload.len - HEADER || !files && (payload.len != HEADER || load u32 payload 0 != BUILD) then return INVALID
  let flags = load u32 payload 4
  let draft = flags == DRAFT || files
  if files then {
    if flags != LINK && flags != PIECES then return INVALID
  } else if flags != LINK && flags != LINK | std.gateway.SOURCE_BUILD_PINNED && !draft then return INVALID
  if out.homeGeneration != 0 then {
    if q.incarnation != 0 then {
      if flags != LINK || files || payload[784] == 0 then return INVALID
    } else {
      let test = files && q.flags == 0 && q.size == u64 std.gateway.TEST_MIB << 20
      if !test && (q.flags != std.gateway.CLIENT || q.size != 0) || payload[784] != 0 then return INVALID
      if draft then {
        var nonce = arr 32 byte
        if q.name[0] != 0 || !randombytes nonce then return INVALID
        q.flags = q.flags | INIT_START_PREVIEW
        let id = std.base58.encode nonce
        std.blit q.name[0..8] "preview-"
        std.blit q.name[8..8 + id.len] id
      }
    }
  } else if draft then return INVALID
  for i in 0..32 { if q.hash[i] != 0 then return INVALID }
  let r = call state out payload
  if r.status != 0 then return if r.status < 0 then r.status else INIT_E_BUILD
  if r.bytes != 40 then return INVALID
  if let obj = state.service.answers.ready then {
    let valid = load u32 obj.bytes 0 == u32 std.gateway.MsgSourceOut && load u32 obj.bytes 4 == 32
    if valid then {
      std.blit q.hash obj.bytes[8..40]
      if payload[784] == 0 then q.flags = q.flags | INIT_START_LINKED
    }
    state.service.answers.ready = Some obj
    if valid then return 0
  }
  INVALID
}

fn call state ref gateway.State, out ref Output, payload str -> SourceReply = {
  if let tx = state.service.sourceTx then {
    let status = submit (ref state.service) true (clone tx) payload[0..HEADER] payload[HEADER..payload.len]
    state.service.sourceTx = Some tx
    if status == CLOSED then return closed (ref state.service)
    if status < 0 then return SourceReply { status = status }
    if let rx = state.service.sourceRx then {
      let reader = clone rx
      state.service.sourceRx = Some rx
      if let r = replies state out reader (load u32 payload 0) payload then return r
    }
    return closed (ref state.service)
  }
  SourceReply { status = INVALID }
}

fn replies state ref gateway.State, out ref Output, rx rchan std.mailbox.Packet, op u32, payload str -> opt SourceReply = {
  var good = true
  loop {
    var packet = if let msg = waitreply state out (clone rx) true then msg else return None
    if packet.size == 4 then idle packet else {
      let r = try decode SourceReply packet.bytes[0..packet.size]
      if r.kind != PART && r.kind != DONE then panic "gateway: unexpected Source reply"
      if let mem = packet.gift then { remember (ref state.service.answers) mem }
      if good && !relay (ref state.service) out (int r.bytes) then {
        print "gateway: could not read Source reply records\n"
        good = false
      }
      if r.kind == DONE then {
        if out.homeGeneration == 0 && good && (r.status == 0 || r.status == 3) then wrote op payload
        return if good then Some r else Some SourceReply { status = INVALID }
      }
      var taken = arr HEADER byte
      store taken 0 TAKEN
      if let tx = state.service.sourceTx then {
        let ok = sendraw tx taken None
        state.service.sourceTx = Some tx
        if !ok then return None
      } else return None
    }
  }
}
