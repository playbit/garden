-- The QUIC cell owns each State until its last connection handle closes.
-- Transport times are monotonic nanoseconds. Only certificate dates use
-- the wall clock supplied to input.
type Work = rec
  live bool,
  space int,
  pn int,
  size int,
  frame arr streams.FRAME_MAX byte

type State = rec
  result Status,
  hs handshake.State,
  loss recovery.State,
  receive arr 3 history.State,
  stream streams.State,
  initialread crypto.Keys,
  initialwrite crypto.Keys,
  local arr 12 byte,
  original arr 12 byte,
  peer arr 20 byte,
  peersize int,
  firstpeer bool,
  initialpeer arr 20 byte,
  initialpeersize int,
  senttopeer bool,
  begun int,
  idle int,
  lastrecv int,
  restartidle bool,
  closing bool,
  closecode int,
  closeframe int,
  invalidpackets int,
  finishedsent bool,
  token arr 1100 byte,
  tokensize int,
  currentseq int,
  retirebefore int,
  cids arr 2 handshake.PeerID,
  work arr 128 Work,
  probe int,
  sendafter int,
  prefix arr 256 byte,
  prefixsize int,
  prefixid int,
  earlyactive bool,
  rejectedbefore int

fn sp level packet.Level -> int = if level == packet.Initial then 0 else if level == packet.Handshake then 1 else 2
fn level n int -> packet.Level = if n == 0 then packet.Initial else if n == 1 then packet.Handshake else packet.Application

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  var diff = byte 0
  for i in 0..a.len { diff = diff | a[i] ^ b[i] }
  diff == 0
}

fn param out view byte, p ref int, id int, value int = {
  packet.put out p id
  packet.put out p (packet.varsize value)
  packet.put out p value
}

fn queue s ref State, space int, data str -> bool = {
  if data.len == 0 || data.len > 960 then return false
  for i in 0..s.work.len {
    if !s.work[i].live then {
      s.work[i].live = true
      s.work[i].space = space
      s.work[i].pn = -1
      s.work[i].size = data.len
      blit s.work[i].frame[0..data.len] data
      return true
    }
  }
  false
}

fn cryptoframe offset int, data str -> arr byte = {
  var b = arr 960 byte
  var p = 0
  packet.put b p 6
  packet.put b p offset
  packet.put b p data.len
  tls.append b p data
  copy b[0..p]
}

fn initialflight s ref State, hello str, chunk int -> bool = {
  var off = 0
  while off < hello.len {
    let end = recovery.smaller hello.len (off + chunk)
    if !queue s 0 (cryptoframe off hello[off..end]) then return false
    off = end
  }
  true
}

fn stageprefix s ref State -> bool = {
  assert s.prefixsize > 0 && s.prefixid < 0
  let id = streams.open s.stream
  if id < 0 then return false
  assert streams.table[s.stream.bank][id].id == 0
  assert streams.write s.stream id s.prefix[0..s.prefixsize] == Ok
  s.prefixid = id
  true
}

-- Local max_idle_timeout is advertised in milliseconds. Zero disables the peer's timer.
const IDLE_MS int = 30000

fn idletimeout peer int -> int = (if peer > 0 && peer < IDLE_MS then peer else IDLE_MS) * 1000000

fn start s ref State, name str, alpn str, ca str, entropy str, now int, wall int, cached ref handshake.Ticket, prefix str -> Status = {
  if prefix.len > s.prefix.len then return Invalid
  if name.len == 0 || name.len > 253 || alpn.len == 0 || alpn.len > 63 || ca.len == 0 || ca.len > 3972 || entropy.len != (if tls.requireshybrid alpn then 152 else 120) || now < 0 then return Invalid
  let bank = s.stream.bank
  s = State { result = Again, peersize = 12, begun = now, lastrecv = now, idle = idletimeout 0, probe = -1, prefixid = -1 }
  s.stream.bank = bank
  blit s.original entropy[64..76]
  blit s.peer[0..s.peersize] s.original
  blit s.local entropy[76..88]
  var b = arr 128 byte
  var p = 0
  param b p 1 IDLE_MS
  param b p 3 1452
  param b p 4 streams.RXDATA
  param b p 5 streams.INITIAL
  param b p 6 streams.INITIAL
  if same alpn "h3" then {
    param b p 7 streams.INITIAL
    param b p 9 streams.PEERS
  } else param b p 8 streams.PEERS
  packet.put b p 12
  packet.put b p 0
  packet.put b p 15
  packet.put b p 12
  tls.append b p s.local
  s.initialread = crypto.initial s.original true
  s.initialwrite = crypto.initial s.original false
  recovery.init s.loss 1200
  if !streams.limits s.stream then return Again
  if same alpn "h3" then {
    s.stream.remotemax = 0
    s.stream.remotecredit = 0
    s.stream.uniremotemax = streams.PEERS
    s.stream.unicredit = streams.PEERS
  }
  let limits = ref cached.params
  let early = prefix.len > 0 && cached.early && limits.data >= prefix.len && limits.bidiremote >= prefix.len && limits.streams > 0
  let hello = handshake.begin s.hs entropy[0..32] entropy[32..64] entropy[88..entropy.len] name alpn ca b[0..p] s.original cached wall now early
  if s.hs.failed || !initialflight s hello 940 then {
    streams.clear s.stream
    s.result = Invalid
    return s.result
  }
  s.prefixsize = prefix.len
  blit s.prefix[0..prefix.len] prefix
  if s.hs.earlyoffered then {
    s.idle = idletimeout limits.idlems
    streams.configure s.stream limits.data limits.bidilocal limits.bidiremote limits.streams
    s.earlyactive = stageprefix s
    if !s.earlyactive then {
      streams.clear s.stream
      return Again
    }
  }
  Ok
}

fn readypayload s ref State, space int, bytes view byte, h ref packet.Header, now int -> opt packet.Opened = {
  let expected = history.expected s.receive[space]
  if space == 0 then return packet.unprotect bytes h s.initialread expected
  if space == 1 && s.hs.hsready then return packet.unprotect bytes h s.hs.hsread expected
  if space == 2 && s.hs.verified then return packet.application bytes h s.hs.app expected now (recovery.pto s.loss true) s.loss.spaces[2].next
  None
}

fn seal s ref State, space int, pn int, data str, pad bool -> arr byte = {
  if space == 0 then return packet.seal s.initialwrite packet.Initial false pn s.peer[0..s.peersize] s.local s.token[0..s.tokensize] data false
  if space == 1 then return packet.seal s.hs.hswrite packet.Handshake false pn s.peer[0..s.peersize] s.local "" data pad
  if s.earlyactive && !s.hs.verified then return packet.seal s.hs.earlywrite packet.Early false pn s.peer[0..s.peersize] s.local "" data false
  packet.seal s.hs.app.write packet.Application s.hs.app.phase pn s.peer[0..s.peersize] s.local "" data pad
}

fn events s ref State, space int, ev ref recovery.Events = {
  for i in 0..s.work.len {
    if !s.work[i].live || s.work[i].space != space || s.work[i].pn < 0 then continue
    for pn in ev.acked {
      if pn == s.work[i].pn then {
        if space == 2 then streams.acknowledge s.stream s.work[i].frame[0..s.work[i].size]
        s.work[i].live = false
      }
    }
    for pn in ev.lost { if pn == s.work[i].pn then s.work[i].pn = -1 }
  }
  if ev.probe then s.probe = space
}

fn retire s ref State, space int = {
  if space == 0 then {
    s.initialread = crypto.Keys { }
    s.initialwrite = crypto.Keys { }
  } else if space == 1 then {
    s.hs.hsread = crypto.Keys { }
    s.hs.hswrite = crypto.Keys { }
  }
  recovery.discard s.loss space
  s.receive[space].pending = false
  for i in 0..s.work.len { if s.work[i].space == space then s.work[i].live = false }
}

fn status s ref State -> Status = s.result

fn open s ref State -> Status, int = {
  if s.prefixsize > 0 then {
    if s.prefixid < 0 && !stageprefix s then return Again, -1
    s.prefixsize = 0
    s.prefix = arr 256 byte
    return Ok, s.prefixid
  }
  let id = streams.open s.stream
  if id < 0 then return Again, -1
  Ok, id
}

fn unistream s ref State, incoming bool -> Status, int = {
  let id = if incoming then streams.acceptfrom s.stream 3 else streams.openuni s.stream
  if id < 0 then return Again, -1
  Ok, id
}

fn accept s ref State -> Status, int = {
  let id = streams.accept s.stream
  if id < 0 then return Again, -1
  Ok, id
}

fn read s ref State, id int -> Result = streams.read s.stream id
fn write s ref State, id int, data str -> Status = streams.write s.stream id data
fn finish s ref State, id int -> Status = streams.finish s.stream id
fn reset s ref State, id int -> Status = streams.reset s.stream id
fn release s ref State, id int = streams.release s.stream id

-- A stateless reset or peer CONNECTION_CLOSE has put the connection in
-- draining. Releasing the last local handle then sends no further packet.
fn fail s ref State, code int, frame int = {
  s.closing = true
  s.closecode = code
  s.closeframe = frame
  s.result = if s.hs.failedverify then Verify else Lost
}

-- APPLICATION_CLOSE omits the triggering transport frame type.
const NO_TRIGGER int = -1

fn applicationclose s ref State, code int = { if s.result == Ok then fail s code NO_TRIGGER }
fn close s ref State = { if s.result == Ok || s.result == Again then fail s 0 0 }

-- Keep one outstanding retirement per sequence, including after packet loss.
-- RFC 9000 section 5.1.2 permits a bounded backlog of twice our CID limit.
fn retirecid s ref State, seq int -> int = {
  var pending = 0
  for i in 0..s.work.len {
    let w = ref s.work[i]
    if w.live && w.space == 2 && w.frame[0] == 25 then {
      var p = 1
      if packet.number w.frame[0..w.size] p == seq then return 0
      pending = pending + 1
    }
  }
  if pending >= 2 * s.cids.len then return errors.CONNECTION_ID_LIMIT
  var b = arr 9 byte
  b[0] = 25
  var p = 1
  packet.put b p seq
  if queue s 2 b[0..p] then 0 else errors.INTERNAL
}

-- RFC 9000 section 19.15. The default active_connection_id_limit is two.
fn newcid s ref State, data str, cursor ref int -> int = {
  var p = copy cursor
  let seq = packet.number data p
  let before = packet.number data p
  let n = tls.take data p 1
  if p < 0 || before > seq || n < 1 || n > 20 || n + 16 > data.len - p then return 7
  if s.peersize == 0 then return 10
  let id = data[p..p + n]
  let token = data[p + n..p + n + 16]
  cursor = p + n + 16
  if before > s.retirebefore then s.retirebefore = before
  if seq < s.retirebefore then return retirecid s seq
  var free = -1
  var existing = -1
  for i in 0..2 {
    let c = ref s.cids[i]
    if c.valid && c.seq < s.retirebefore then {
      let err = retirecid s c.seq
      if err != 0 then return err
      c.valid = false
    }
    if !c.valid then free = i else if c.seq == seq then {
      if !same id c.bytes[0..c.size] || !same token c.token then return 10
      existing = i
    } else if same id c.bytes[0..c.size] || (c.seq != 0 || s.hs.params.hastoken) && same token c.token then return 10
  }
  if existing < 0 then {
    if free < 0 then return errors.CONNECTION_ID_LIMIT
    s.cids[free] = handshake.PeerID { valid = true, seq = seq, size = n }
    blit s.cids[free].bytes[0..n] id
    blit s.cids[free].token token
  }
  if s.currentseq < s.retirebefore then {
    blit s.peer[0..n] id
    s.peersize = n
    s.currentseq = seq
    s.senttopeer = false
  }
  0
}

fn stateless s ref State, bytes str -> bool = {
  if bytes.len < 21 || !s.senttopeer then return false
  let token = bytes[bytes.len - 16..bytes.len]
  for i in 0..2 {
    let c = ref s.cids[i]
    if c.valid && c.seq == s.currentseq && (c.seq != 0 || s.hs.params.hastoken) then {
      let low = load u64 c.token 0 ^ load u64 token 0
      let high = load u64 c.token 8 ^ load u64 token 8
      return low | high == 0
    }
  }
  false
}

-- The fixed Initial prefix and CID length fields take 7 bytes. Length,
-- packet number and tag take 2, 4 and 16. The CIDs and token vary.
fn initialroom s ref State, destlen int -> int = {
  1200 - 7 - destlen - s.local.len - packet.varsize s.tokensize - s.tokensize - 2 - 4 - 16
}

-- A Retry keeps the ClientHello and packet number sequence. Its new
-- destination CID selects fresh Initial keys and restarts loss recovery.
-- RFC 9000 section 17.2.5.3 preserves packet numbers across Retry.
-- Queue fragments for the longest CID the first server Initial can select,
-- with 7 bytes for CRYPTO type, offset and length. Wait for 1-RTT to
-- retransmit the prefix under the new CID.
fn handleretry s ref State, bytes str, h ref retry.Header = {
  let cid = bytes[h.src..h.src + h.srclen]
  let token = bytes[h.token..bytes.len - 16]
  if s.firstpeer || s.hs.retried || !same bytes[h.dest..h.dest + h.destlen] s.local || same cid s.original || token.len == 0 || token.len > s.token.len || !retry.valid bytes s.original then return
  s.hs.retried = true
  s.hs.retrysize = cid.len
  s.peersize = cid.len
  blit s.hs.retryid[0..cid.len] cid
  blit s.peer[0..cid.len] cid
  s.tokensize = token.len
  blit s.token[0..token.len] token
  s.initialread = crypto.initial cid true
  s.initialwrite = crypto.initial cid false
  let initialpn = s.loss.spaces[0].next
  let applicationpn = s.loss.spaces[2].next
  if s.earlyactive then abandonprefix s
  recovery.init s.loss 1200
  s.loss.spaces[0].next = initialpn
  s.loss.spaces[2].next = applicationpn
  for i in 0..s.work.len { s.work[i].live = false }
  assert initialflight s s.hs.transcript[0..s.hs.used] (recovery.smaller 940 (initialroom s s.peer.len - 7))
}

-- RFC 9000 sections 6.2 and 17.2.1. A v1-only client abandons a
-- matching first flight when the peer offers only other versions.
fn incompatible s ref State, bytes str -> bool = {
  if s.result != Again || s.firstpeer || s.hs.retried || s.loss.spaces[0].next == 0 then return false
  let src = 6 + s.local.len
  let versions = src + 1 + s.original.len
  if bytes.len < versions + 4 || (bytes.len - versions) % 4 != 0 || bytes[0] & 0x80 == 0 then return false
  var p = 1
  if tls.take bytes p 4 != 0 || int bytes[5] != s.local.len || int bytes[src] != s.original.len then return false
  if !same bytes[6..src] s.local || !same bytes[src + 1..versions] s.original then return false
  p = versions
  while p < bytes.len { if tls.take bytes p 4 == 1 then return false }
  true
}

fn owns s ref State, bytes str -> bool = {
  if incompatible s bytes then return true
  if let h = retry.header bytes then {
    if same bytes[h.dest..h.dest + h.destlen] s.local then return true
  }
  if let h = packet.header bytes 12 then {
    if same bytes[h.dcid..h.dcid + h.dlen] s.local then return true
  }
  false
}

fn abandonprefix s ref State = {
  s.earlyactive = false
  s.hs.earlywrite = crypto.Keys { }
  s.prefixid = -1
  recovery.discard s.loss 2
  streams.init s.stream
  for i in 0..s.work.len { if s.work[i].space == 2 then s.work[i].live = false }
}

-- RFC 9001 section 4.6.2 resets streams and discards rejected packets.
fn installed s ref State -> bool = {
  s.loss.handshakekeys = s.hs.hsready
  if s.hs.verified && !s.finishedsent then {
    let p = ref s.hs.params
    if s.hs.earlyoffered && !s.hs.earlyaccepted then {
      s.rejectedbefore = s.loss.spaces[2].next
      if s.earlyactive then abandonprefix s
    }
    if s.earlyactive then streams.table[s.stream.bank][s.prefixid].txlimit = p.bidiremote
    s.earlyactive = false
    s.hs.earlywrite = crypto.Keys { }
    streams.configure s.stream p.data p.bidilocal p.bidiremote p.streams
    s.stream.unidata = p.unidata
    s.stream.unipeerlimit = p.unistreams
    s.loss.maxdelay = p.maxackdelayms * 1000000
    s.idle = idletimeout p.idlems
    s.cids[1] = p.preferred
    s.cids[0].valid = true
    s.cids[0].size = s.peersize
    s.cids[0].token = p.token
    blit s.cids[0].bytes[0..s.peersize] s.peer[0..s.peersize]
    if !queue s 1 (cryptoframe 0 s.hs.clientflight[0..s.hs.clientsize]) then return false
    s.finishedsent = true
    s.result = Ok
  }
  true
}

-- The client has issued only the CID carried by this packet.
fn frames s ref State, space int, data str, now int, wall int, trigger ref int -> int = {
  if data.len == 0 then return errors.PROTOCOL_VIOLATION
  var p = 0
  while p < data.len {
    let start = p
    let kind = packet.number data p
    trigger = if p < 0 then 0 else kind
    if p < 0 || kind > 30 then return errors.FRAME_ENCODING
    if p - start != packet.varsize kind then return errors.PROTOCOL_VIOLATION
    if kind == 0 then continue
    if kind == 2 || kind == 3 then {
      var ranges = buffer 728 recovery.Range
      let delay = history.ranges data p ranges
      if delay < 0 then return errors.FRAME_ENCODING
      if space == 2 && s.rejectedbefore > 0 && ranges[ranges.len - 1].lo < s.rejectedbefore then return errors.PROTOCOL_VIOLATION
      if kind == 3 then {
        for _ in 0..3 { packet.number data p }
        if p < 0 then return errors.FRAME_ENCODING
      }
      var ev = recovery.Events { }
      if !recovery.ack s.loss space ranges (recovery.delayns delay s.hs.params.ackdelayexponent) now ev then return errors.PROTOCOL_VIOLATION
      events s space ev
      continue
    }
    if kind == 28 || kind == 29 && space == 2 then {
      packet.number data p
      if kind == 28 then { packet.number data p }
      let reason = packet.number data p
      if p < 0 || reason > data.len - p then return errors.FRAME_ENCODING
      s.result = Lost
      return 0
    }
    s.receive[space].pending = true
    if kind == 1 then continue
    if kind == 6 then {
      let off = packet.number data p
      let n = packet.number data p
      if p < 0 || n > data.len - p then return errors.FRAME_ENCODING
      if !handshake.feed s.hs (level space) off data[p..p + n] s.peer[0..s.peersize] wall now then return s.hs.error
      if !installed s then return errors.INTERNAL
      p = p + n
      continue
    }
    if space != 2 then return errors.PROTOCOL_VIOLATION
    match kind {
      30 => {
        if !s.loss.confirmed then {
          s.loss.confirmed = true
          retire s 1
        }
      }
      24 => {
        let code = newcid s data p
        if code != 0 then return code
      }
      26 | 27 => {
        if data.len - p < 8 then return errors.FRAME_ENCODING
        if kind == 26 then {
          var response = arr 9 byte
          response[0] = 27
          blit response[1..9] data[p..p + 8]
          if !queue s 2 response then return errors.INTERNAL
        } else return errors.PROTOCOL_VIOLATION
        p = p + 8
      }
      7 => {
        let n = packet.number data p
        if p < 0 || n < 1 || n > data.len - p then return errors.FRAME_ENCODING
        p = p + n
      }
      25 => {
        packet.number data p
        if p < 0 then return errors.FRAME_ENCODING
        return errors.PROTOCOL_VIOLATION
      }
      _ => {
        let code = streams.frame s.stream kind data p
        if code != 0 then return code
      }
    }
  }
  0
}

-- Reserved bits are checked only after successful authentication.
-- Only packets using the first authenticated server SCID belong to the
-- handshake, even when a newer ID has become the outbound destination.
fn input s ref State, data str, now int, wall int = {
  if data.len == 0 || data.len > 1452 || s.result != Again && s.result != Ok then return
  if incompatible s data then {
    s.result = Lost
    return
  }
  if let h = retry.header data then {
    var r = h
    handleretry s data r
    return
  }
  var off = 0
  while off < data.len {
    var bytes = copy data[off..data.len]
    if let hdr = packet.header bytes 12 then {
      var h = hdr
      let space = sp h.level
      off = off + h.end
      if h.discard || !same bytes[h.dcid..h.dcid + h.dlen] s.local then continue
      if h.level == packet.Early || s.loss.spaces[space].retired then continue
      if space < 2 && s.firstpeer && !same bytes[h.scid..h.scid + h.slen] s.initialpeer[0..s.initialpeersize] then continue
      if space == 1 && !s.firstpeer then continue
      if let opened = readypayload s space bytes h now then {
        if bytes[0] & (if space == 2 then byte 0x18 else byte 0x0c) != 0 then {
          fail s errors.PROTOCOL_VIOLATION 0
          return
        }
        if space == 0 && !s.firstpeer then {
          let id = bytes[h.scid..h.scid + h.slen]
          s.initialpeersize = id.len
          blit s.initialpeer[0..id.len] id
          s.peersize = id.len
          s.peer = s.initialpeer
          s.firstpeer = true
        }
        if !history.record s.receive[space] opened.number now then continue
        s.lastrecv = now
        s.restartidle = true
        var trigger = 0
        let code = frames s space bytes[opened.offset..opened.offset + opened.length] now wall trigger
        if code != 0 then fail s code trigger
        if s.result != Again && s.result != Ok then return
      } else {
        if s.hs.app.keyerror then {
          fail s errors.KEY_UPDATE 0
          return
        }
        s.invalidpackets = s.invalidpackets + 1
        if s.invalidpackets >= keys.INVALID_LIMIT - 1 then {
          fail s errors.AEAD_LIMIT_REACHED 0
          return
        }
      }
    } else {
      return
    }
  }
}

-- Retransmit from the oldest encryption level first. A PTO may send
-- outstanding CRYPTO again before the first packet is declared lost.
fn selectwork s ref State, now int -> int = {
  let early = s.earlyactive && (s.hs.phase < 3 || s.hs.earlyaccepted)
  if s.probe < 0 && now < recovery.sendat s.loss then {
    s.sendafter = recovery.sendat s.loss
    return -1
  }
  for space in 0..3 {
    if s.probe >= 0 && space != s.probe then continue
    if s.loss.spaces[space].retired || space == 2 && !s.hs.verified && !early then continue
    for i in 0..s.work.len {
      let w = ref s.work[i]
      if !w.live || w.space != space then continue
      if space == 2 && !streams.needed s.stream w.frame[0..w.size] then {
        w.live = false
        continue
      }
      if w.pn < 0 && recovery.cansend s.loss 1200 || s.probe == space then return i
    }
  }
  if s.probe >= 0 then {
    var ping = arr 1 byte
    ping[0] = 1
    if queue s s.probe ping then {
      for i in 0..s.work.len {
        if s.work[i].live && s.work[i].space == s.probe && s.work[i].pn < 0 then return i
      }
    }
  }
  if !s.hs.verified && !early || !recovery.cansend s.loss 1200 then return -1
  for i in 0..s.work.len {
    if !s.work[i].live then {
      let data = streams.next s.stream
      if data.len == 0 then return -1
      assert data.len <= s.work[i].frame.len
      s.work[i].live = true
      s.work[i].space = 2
      s.work[i].pn = -1
      s.work[i].size = data.len
      blit s.work[i].frame[0..data.len] data
      return i
    }
  }
  -1
}

-- RFC 9000 section 10.1 gives even a short peer idle timer three PTOs.
fn wake s ref State -> int = {
  let floor = recovery.times (recovery.pto s.loss s.loss.confirmed) 3
  let idle = recovery.plus s.lastrecv (recovery.larger s.idle floor)
  if s.result == Again then return recovery.smaller (recovery.plus s.begun 5000000000) idle
  idle
}

-- For a connection whose packets wait for a route: the handshake's five
-- seconds still end it, as drive would, but not before `routeby`, the end
-- of the provider's wait for one. The time to look again, 0 for none.
fn held s ref State, now int, routeby int -> int = {
  if s.result != Again then return 0
  let due = recovery.larger (wake s) routeby
  if now >= due then {
    s.result = Lost
    return 0
  }
  due
}

-- The route a held connection waited for is there. It has sent nothing, so
-- the handshake's time starts now.
fn unheld s ref State, now int = {
  if s.result != Again then return
  s.begun = now
  s.lastrecv = now
}

fn deadline s ref State -> int = {
  if s.result != Again && s.result != Ok then return 0
  var due = wake s
  if s.sendafter > 0 then due = recovery.smaller due s.sendafter
  if s.hs.app.retained && s.hs.app.olduntil < due then due = s.hs.app.olduntil
  let a = recovery.timer s.loss (if s.loss.activity >= 0 then s.loss.activity else s.begun)
  if a.time >= 0 && a.time < due then return a.time
  due
}

-- RFC 9001 section 6.6. Initial numbers survive Retry and 0-RTT
-- numbers precede the first 1-RTT phase, giving conservative counts.
fn keyuses s ref State, space int -> int = {
  let pn = s.loss.spaces[space].next
  if space == 2 && s.hs.verified then pn - s.hs.app.sendbase else pn
}

-- RFC 9000 sections 12.3 and 17.1. A four-byte packet number must fit
-- in full before the first ACK and in the peer's decoding window afterward.
fn numberfits s ref State, space int -> bool = {
  let q = ref s.loss.spaces[space]
  if q.largest < 0 then q.next <= 0xffffffff else q.next - q.largest < 0x80000000
}

-- A client can still have both Handshake and 1-RTT keys before
-- confirmation. Convert an application error at the lower level (§10.2.3).
fn closepacket s ref State, space int -> arr byte = {
  if !numberfits s space || keyuses s space >= keys.PACKET_LIMIT then return copy ""
  var b = arr 18 byte
  var p = 0
  let app = space == 2 && s.closeframe == NO_TRIGGER
  packet.put b p (if app then 29 else 28)
  packet.put b p (if !app && s.closeframe == NO_TRIGGER then 12 else s.closecode)
  if !app then packet.put b p (if s.closeframe < 0 then 0 else s.closeframe)
  packet.put b p 0
  let pn = s.loss.spaces[space].next
  s.loss.spaces[space].next = pn + 1
  seal s space pn b[0..p] false
}

-- Exhaustion ends the entire connection without even a closing packet.
-- Initial ACKs are padded to 1200 and therefore consume congestion and
-- pacing credit even without an ack-eliciting frame (RFC 9002 §2).
-- Send a pending handshake ACK before retiring its keys or sending work
-- from a later space. Retain the selected work for the next send.
-- An Initial ACK is padded and consumes 1200 bytes of flight. Leave
-- it pending when credit runs out so a probe or pure ACK can proceed.
-- RFC 9000 section 8.2.2. Only the packet remains in flight.
fn drive s ref State, now int -> arr byte = {
  for space in 0..3 {
    if s.loss.spaces[space].next >= 0x3fffffffffffffff then {
      s.result = Lost
      s.closing = false
      return copy ""
    }
  }
  s.sendafter = 0
  if s.result == Ok && s.hs.verified && !keys.sendready s.hs.app s.loss.spaces[2].next s.loss.spaces[2].largest s.loss.confirmed now then {
    fail s errors.AEAD_LIMIT_REACHED 0
  }
  if s.closing then {
    s.closing = false
    let space = if s.hs.verified then 2 else if s.hs.hsready then 1 else 0
    let last = closepacket s space
    if space == 2 && s.hs.hsready && !s.loss.confirmed && !s.loss.spaces[1].retired then {
      let first = closepacket s 1
      var both = buffer byte
      for b in first { push both b }
      for b in last { push both b }
      return copy both[0..both.len]
    }
    return last
  }
  if s.result != Again && s.result != Ok then return copy ""
  if now >= wake s then {
    s.result = Lost
    return copy ""
  }
  if s.hs.verified && s.prefixsize > 0 && s.prefixid < 0 then { let _ = stageprefix s }
  let a = recovery.timer s.loss now
  if a.time >= 0 && now >= a.time then {
    var ev = recovery.Events { }
    recovery.expire s.loss a now ev
    events s a.space ev
  }
  var k = selectwork s now
  var space = if k >= 0 then s.work[k].space else -1
  for j in 0..3 {
    if j == 0 && (!recovery.cansend s.loss 1200 || now < recovery.sendat s.loss) then continue
    if k >= 0 && s.probe == space then break
    if s.receive[j].pending && !s.loss.spaces[j].retired && (space < 0 || j < space) then {
      space = j
      k = -1
      break
    }
  }
  if space < 0 then return copy ""
  let pn = s.loss.spaces[space].next
  if !numberfits s space then {
    fail s errors.INTERNAL 0
    return copy ""
  }
  if keyuses s space >= keys.PACKET_LIMIT - 1 then {
    fail s errors.AEAD_LIMIT_REACHED 0
    return copy ""
  }
  var payload = arr 1100 byte
  var p = 0
  if s.receive[space].pending then {
    var ack = history.encode s.receive[space] s.receive[space].count now
    let room = if space == 0 then recovery.smaller payload.len (initialroom s s.peersize) else payload.len
    if ack.len > room then ack = history.encode s.receive[space] 1 now
    if k < 0 || ack.len + s.work[k].size <= room || s.probe != space then {
      if k >= 0 && ack.len + s.work[k].size > room then k = -1
      tls.append payload p ack
      s.receive[space].pending = false
    }
  }
  if k >= 0 then {
    tls.append payload p s.work[k].frame[0..s.work[k].size]
    s.work[k].pn = pn
  }
  let pathresponse = k >= 0 && space == 2 && s.work[k].frame[0] == 27
  let bytes = seal s space pn payload[0..p] pathresponse
  if pathresponse then s.work[k].live = false
  if !recovery.sent s.loss space pn now (if k >= 0 || space == 0 then bytes.len else 0) (k >= 0) then {
    fail s errors.INTERNAL 0
    return copy ""
  }
  if s.firstpeer then s.senttopeer = true
  if k >= 0 && s.probe == space then s.probe = -1
  if k >= 0 && s.restartidle then {
    s.lastrecv = now
    s.restartidle = false
  }
  if space == 1 && !s.loss.spaces[0].retired then retire s 0
  bytes
}
