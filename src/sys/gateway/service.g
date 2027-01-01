-- Requests to the root's init and Source services. Each has one request
-- outstanding until its final reply, so their shared objects are stable
-- while we deliver the reply, including while the requester is blocked.
type InitReply = rec
  kind u32,
  flags u32,
  result int,
  incarnation u64,
  hash arr 32 byte

type SourceReply = rec kind u32, bytes u32, status int
type Mapped = rec memory cap Memory, bytes view byte in memory
type ReplyMemory = rec pending opt cap Memory, ready opt Mapped

type State = rec
  halt opt wchan arr byte,
  initTx opt wchan arr byte,
  initRx opt rchan std.mailbox.Packet,
  sourceTx opt wchan arr byte,
  sourceRx opt rchan std.mailbox.Packet,
  transfer opt Mapped,
  listing ReplyMemory,
  answers ReplyMemory,
  notified bool,
  sentInit bool,
  sentSource bool

-- secondHash names the STAGE init image or the STAGE_SOURCE or CHOOSE precondition.
type Request = rec
  kind u32,
  flags u32,
  cell u64,
  incarnation u64,
  size u64,
  hash arr 32 byte,
  secondHash arr 32 byte,
  name arr 1024 byte

type Target = rec cell u32, reserved u32, incarnation u64

-- The root service operations on the private Channel (cell/init.h).
const INIT_START u32 = 1

const INIT_START_PREVIEW u32 = 32
const INIT_START_LINKED u32 = 128
const INIT_STOP u32 = 2
const INIT_HALT u32 = 3
const INIT_PUSH u32 = 4
const INIT_PIN u32 = 5
const INIT_UNPIN u32 = 6
const INIT_BINARIES u32 = 7
const INIT_COLLECT u32 = 8
const INIT_STAGE u32 = 9
const INIT_ACTIVATE u32 = 10
const INIT_GOOD u32 = 11
const INIT_ROOTS u32 = 12
const INIT_PAUSE u32 = 13
const INIT_RESUME u32 = 14
const INIT_RETIRE u32 = 15
const INIT_STAGE_SOURCE u32 = 16
const INIT_CHOOSE u32 = 17
const INIT_COMPLETIONS u32 = 18
const INIT_FORGET u32 = 19
const INIT_RELEASE u32 = 20
const INIT_REPLY_UNSAVED u32 = 1
const COMPLETED u32 = 129
const HALT u32 = 8
const STATUS_CHANGED u32 = 102
const TRANSFER_SIZE int = 0x100000
const INVALID int = -1
const CLOSED int = -8
const INIT_E_BUILD int = -37

fn mapped mem cap Memory -> opt Mapped = {
  if memsize mem < TRANSFER_SIZE then return None
  if let b = map mem then Some Mapped { mem, b } else None
}

-- The peer grants its reply object once. Keep a refused mapping's handle
-- so the next request can retry without another grant.
fn remember holder ref ReplyMemory, mem cap Memory = {
  if holder.ready then return
  if holder.pending then return
  if memsize mem >= TRANSFER_SIZE then holder.pending = Some mem
}

fn takeReply holder ref ReplyMemory -> opt Mapped = {
  if let obj = holder.ready then return Some obj
  if let mem = holder.pending then {
    if let bytes = map mem then return Some Mapped { mem, bytes } else holder.pending = Some mem
  }
  None
}

-- The producer keeps its writer and gives each reader a READ clone on
-- the first request with bulk data. A TAKEN carries no bulk data.
fn submit state ref State, source bool, writer wchan arr byte, request str, data str -> int = {
  if data.len == 0 then return if sendraw writer request None then 0 else CLOSED
  if data.len > TRANSFER_SIZE then return INVALID
  if let held = state.transfer then state.transfer = Some held else {
    if let mem = memcreate TRANSFER_SIZE then state.transfer = mapped mem
  }
  if let obj = state.transfer then {
    std.blit obj.bytes[0..data.len] data
    let first = if source then !state.sentSource else !state.sentInit
    let ok = if first then sendraw writer request (Some (clone obj.memory)) else sendraw writer request None
    state.transfer = Some obj
    if !ok then return CLOSED
    if source then state.sentSource = true else state.sentInit = true
    return 0
  }
  FULL
}

fn waiting home bool -> opt MonoTime = if home then Some (monotime () + 500ms) else None

-- A new Home grant may arrive while either service is working. Init's
-- completion notices also share the reply Channel with ordinary answers.
-- AGENT_WAITING tells the host when a port request may be queued behind
-- this Home turn. Keep its timeout for the time it actually gets to run.
fn waitreply state ref gateway.State, out ref Output, rx rchan std.mailbox.Packet, source bool -> opt std.mailbox.Packet = {
  var port = Output { channel = operator out }
  var notice = waiting (out.homeGeneration != 0)
  var stopping = false
  loop {
    select {
      recv state.boots message => {
        var b = try message
        event state b port
      }
      recv rx reply => {
        if stopping then settle (ref state.service)
        if let packet = reply then {
          if source || packet.size != 4 then return Some packet else notify (ref state.service) packet
        } else return None
      }
      until (if source then bounded.sooner notice else notice) => {
        if source && bounded.due () then stopping = bounded.halt (ref state.service) else {
          emit port 200 ""
          notice = Some (monotime () + 500ms)
        }
      }
    }
  }
}

-- Take init's answer to the STOP that bounded.halt sent, before anybody
-- else reads that Channel. Source may have ended meanwhile.
fn settle state ref State = {
  if let rx = state.initRx then {
    var input = clone rx
    state.initRx = Some rx
    loop {
      let packet = try recv input
      if packet.size != 4 then return
      notify state packet
    }
  }
}

fn notify state ref State, message std.mailbox.Packet = {
  var packet = message
  if state.notified || packet.size != 4 || load u32 packet.bytes 0 != INIT_COMPLETIONS then panic "gateway: invalid completion notice"
  if let _ = packet.gift then panic "gateway: attached completion notice"
  state.notified = true
}

-- Only between turns. Even a child that died during START follows its DONE.
fn drain state ref gateway.State, port ref Output = {
  state.service.notified = false
  let r = ask state port { kind = INIT_COMPLETIONS } ""
  if r.result != 0 then panic "gateway: completion drain failed"
}

fn ask state ref gateway.State, out ref Output, q Request, data str -> InitReply = {
  if let tx = state.service.initTx then {
    let status = submit (ref state.service) false (clone tx) (encode q) data
    state.service.initTx = Some tx
    if status < 0 then return InitReply { result = status }
    if let rx = state.service.initRx then {
      let input = clone rx
      state.service.initRx = Some rx
      let reply = waitreply state out input false
      if let answer = reply then {
        var packet = answer
        if q.kind == INIT_COMPLETIONS then {
          if packet.size == 0 || packet.size > 1024 || packet.size % 32 != 0 then panic "gateway: invalid completion batch"
          if let _ = packet.gift then panic "gateway: attached completion batch"
          for i in 0..packet.size / 32 { emit out COMPLETED packet.bytes[i * 32..i * 32 + 32] }
          return InitReply { }
        }
        if packet.size < 56 || packet.size > 568 then panic "gateway: invalid init reply"
        let r = try decode InitReply packet.bytes[0..56]
        if r.kind != q.kind || packet.size != 56 && (r.kind != INIT_START || r.result >= 0) then panic "gateway: unexpected init reply"
        if packet.size != 56 then emit out (u32 std.gateway.MsgSourceErr) packet.bytes[56..packet.size]
        if let mem = packet.gift then {
          if q.kind == INIT_BINARIES || q.kind == INIT_STAGE || q.kind == INIT_ROOTS || q.kind == INIT_STAGE_SOURCE then {
            remember (ref state.service.listing) mem
          }
        }
        return r
      }
      return InitReply { result = CLOSED }
    }
  }
  InitReply { result = INVALID }
}

fn idle reply std.mailbox.Packet = {
  var p = reply
  if p.size != 4 || load u32 p.bytes 0 != STATUS_CHANGED then panic "gateway: unexpected unsolicited Source reply"
  if let _ = p.gift then panic "gateway: Source notice with Memory"
  home.share ()
}

fn handle state ref gateway.State, out ref Output, kind u32, payload str -> bool = {
  use std.gateway
  if kind == u32 gateway.MsgSource then {
    source.serve state out payload
    return true
  }
  if kind == u32 gateway.MsgStop || kind == u32 gateway.MsgPause || kind == u32 gateway.MsgResume then {
    if payload.len != 4 && payload.len != 16 then {
      bad out kind (u32 payload.len) gateway.ErrorSize
      return true
    }
    let cell = load u32 payload 0
    var generation = u64 0
    if payload.len == 16 then {
      if load u32 payload 4 != 0 then {
        done out kind INVALID
        return true
      }
      generation = load u64 payload 8
    }
    let op = if kind == u32 gateway.MsgStop then INIT_STOP else if kind == u32 gateway.MsgPause then INIT_PAUSE else INIT_RESUME
    let r = ask state out { kind = op, cell = u64 cell, incarnation = generation } ""
    done out kind r.result
    return true
  }
  if kind == HALT then {
    if payload.len != 0 then bad out kind (u32 payload.len) gateway.ErrorSize else {
      done out kind 0
      if let halt = state.service.halt then {
        try send halt (encode Request { kind = INIT_HALT })
        state.service.halt = Some halt
        return true
      }
      let _ = ask state out { kind = INIT_HALT } ""
      panic "gateway: init answered HALT"
    }
    return true
  }
  cache.serve state out kind payload
}
