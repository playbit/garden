-- The QUIC system cell implemented in G. It uses the experimental transport in
-- std.quic to serve connection and stream requests from other cells over UDP.

-- The provider holds all transport state on the dispatcher. A reader on
-- each issued request channel observes the last caller dropping its SEND
-- handle. A generation rejects a late notification after a slot is reused.
type Event = rec
  c int,
  stream int,
  gen int,
  size int,
  body arr 2056 byte

type Port = rec reader opt task int, gen int

-- Transport deadlines are nanoseconds from the monotonic clock origin.
-- A transport with no deadline returns zero.
const ZERO MonoTime = 0

type Stream = rec port Port, reply opt wchan arr byte, readdeadline MonoTime

-- A lost connection releases its packet engine immediately. An issued
-- receive endpoint can outlive it with at most one receive window of data.
type Ended = rec
  stream Stream,
  bytes buffer std.quic.streams.RXWINDOW byte,
  offset int,
  last std.quic.Status,
  stopped bool

global ended arr 12 Ended

type Connection = rec
  live bool,
  peerclosed bool,
  peer std.quic.device.Address,
  prefixed bool,
  acceptdeadline MonoTime,
  draininput bool,
  cachekey arr 32 byte,
  pending opt wchan std.quic.ConnOffer,
  port Port,
  reply opt wchan std.quic.StreamOffer,
  streams arr std.quic.streams.SLOTS Stream

type Retry = rec due MonoTime, port Port, reply opt wchan std.quic.StreamOffer

global retry Retry

type Cached = rec key arr 32 byte, value std.quic.handshake.Ticket

type Origin = rec
  port u16,
  name u16,
  alpn u16,
  ca u16

global tickets arr 8 Cached
global nextticket int
global states arr std.quic.streams.CONNECTIONS std.quic.transport.State
global serial int
global count int

-- Discovery and sign-in can dial the same hostname before DHCP or DNS answers.
-- Share only the outstanding address question. Each dial still authenticates
-- its own connection with its requested port, name, ALPN and trust anchor.
type Lookup = rec
  requests arr 4 opt std.quic.Request,
  count int,
  name buffer 253 byte,
  query buffer std.quic.dns.QUERY_MAX byte,
  retry MonoTime,
  expires MonoTime

global resolver std.quic.device.Address

fn reader c int, s int, gen int, rx rchan arr byte, events wchan Event -> int = {
  for bytes in rx {
    var e = Event { c = c, stream = s, gen = gen, size = bytes.len }
    if bytes.len <= 2056 then std.blit e.body[0..bytes.len] bytes
    if !send events e then return 0
  }
  let _ = send events Event { c = c, stream = s, gen = gen, size = -1 }
  0
}

fn watch port ref Port, c int, s int, rx rchan arr byte, events wchan Event = {
  serial = serial + 1
  port.gen = serial
  port.reader = Some (spawn coro reader c s serial rx events)
}

fn connectreply out wchan std.quic.ConnOffer, op std.quic.Op, status std.quic.Status = {
  let _ = select {
    send out std.quic.ConnOffer { head = std.quic.Header { op, status } } ok => ok
    default => false
  }
}

fn reserveclock q ref std.quic.Request, events wchan Event = {
  use std.quic
  var reserved = q.head.status != quic.Ok || q.port != 0 || q.namesize != 0 || q.alpnsize != 0 || q.casize != 0
  for b in q.ip { reserved = reserved || b != 0 }
  for b in q.body { reserved = reserved || b != 0 }
  if reserved || retry.port.gen != 0 then {
    connectreply (clone q.reply) quic.WaitRetry (if reserved then quic.Invalid else quic.Again)
    return
  }
  let tx, rx = channel arr byte 1
  let put, get = channel quic.StreamOffer 1
  let offer = quic.ConnOffer { head = quic.Header { quic.WaitRetry, quic.Ok }, out = Some tx, inbox = Some get }
  let sent = select {
    send q.reply offer ok => ok
    default => false
  }
  if sent then {
    retry.reply = Some put
    watch retry.port (-2) 0 rx events
  }
}

fn armclock e ref Event = {
  if e.gen != retry.port.gen then return
  let ms = load u32 e.body 0
  if e.size != 4 || ms == 0 || ms > 3200 || retry.due != 0 then retry = Retry { } else retry.due = monotime () + int ms * 1ms
}

fn earlier next opt MonoTime, candidate MonoTime -> opt MonoTime = {
  if let t = next then if t <= candidate then return t
  candidate
}

fn retrydeadline now MonoTime -> opt MonoTime = {
  let clock = ref retry
  if clock.due != 0 && clock.due <= now then {
    clock.due = 0
    if let reply = clock.reply then {
      var offer = arr 40 byte
      store offer 0 std.quic.Header { std.quic.WaitRetry, std.quic.Ok }
      let sent = sendraw reply offer None
      if sent then clock.reply = Some reply else clock.port = Port { }
    }
  }
  if clock.due == 0 then None else Some clock.due
}

fn valid q ref std.quic.Request -> bool = {
  use std.quic
  let n = int q.namesize
  var used = n + int q.alpnsize + int q.casize
  if q.head.op != quic.Connect && q.head.op != quic.ConnectOpen || q.head.status != quic.Ok || q.port == 0 || n == 0 || n > 253 || q.alpnsize == 0 || q.alpnsize > 63 || q.casize == 0 || used > 3972 then return false
  if q.head.op == quic.ConnectOpen then {
    if used > q.body.len - 34 then return false
    let prefix = int q.body[used] + 256 * int q.body[used + 1]
    if prefix == 0 || prefix > quic.PREFIX_MAX || prefix > q.body.len - used - 34 then return false
    var scope = byte 0
    for i in used + 2..used + 34 { scope = scope | q.body[i] }
    if scope == 0 then return false
    used = used + 34 + prefix
  }
  var label = 0
  for i in 0..n {
    let ch = q.body[i]
    if ch == 46 then {
      if label == 0 || q.body[i - 1] == 45 then return false
      label = 0
    } else {
      if !(ch >= 48 && ch <= 57 || ch >= 65 && ch <= 90 || ch >= 97 && ch <= 122 || ch == 45 && label != 0) then return false
      label = label + 1
      if label > 63 then return false
    }
  }
  if label == 0 || q.body[n - 1] == 45 then return false
  for i in used..3972 { if q.body[i] != 0 then return false }
  true
}

-- The requester supplies a private scope; the tuple includes the server name,
-- exact ALPN, port and trust anchor. None of the scope bytes are retained.
fn cachekey q ref std.quic.Request, end int -> arr 32 byte = {
  var tuple = arr 3980 byte
  store tuple 0 Origin { q.port, q.namesize, q.alpnsize, q.casize }
  std.blit tuple[8..8 + end] q.body[0..end]
  std.quic.crypto.hmac q.body[end + 2..end + 34] (sha256 tuple[0..8 + end])
}

fn taketicket key str -> std.quic.handshake.Ticket = {
  for i in 0..tickets.len {
    if tickets[i].value.size > 0 && std.quic.transport.same tickets[i].key key then {
      let ticket = tickets[i].value
      tickets[i] = Cached { }
      return ticket
    }
  }
  std.quic.handshake.Ticket { }
}

fn saveticket key arr 32 byte, value ref std.quic.handshake.Ticket = {
  for i in 0..tickets.len {
    if tickets[i].value.size > 0 && std.quic.transport.same tickets[i].key key then {
      tickets[i].value = copy value
      return
    }
  }
  tickets[nextticket] = Cached { key, copy value }
  nextticket = (nextticket + 1) % tickets.len
}

-- P-256 scalars are sampled uniformly from [1,n). A rejection
-- resamples only this group's independent random bytes.
fn start connections ref arr 4 Connection, q ref std.quic.Request = {
  use std.quic
  if !valid q then {
    connectreply (clone q.reply) q.head.op quic.Invalid
    return
  }
  for i in 0..4 {
    if !connections[i].live then {
      let n = int q.namesize
      let a = n + int q.alpnsize
      let b = a + int q.casize
      let hybrid = quic.tls.requireshybrid q.body[n..a]
      let seedsize = if hybrid then 152 else 120
      var seed = arr 152 byte
      var good = randombytes seed[0..seedsize]
      if !hybrid && good then {
        for _ in 0..4 {
          if quic.p256dh.valid seed[88..120] then break
          good = randombytes seed[88..120]
          if !good then break
        }
        good = good && quic.p256dh.valid seed[88..120]
      }
      if !good then {
        erasebytes seed
        connectreply (clone q.reply) q.head.op quic.Lost
        return
      }
      var offset = b
      var size = 0
      var cached = quic.handshake.Ticket { }
      if q.head.op == quic.ConnectOpen then {
        offset = b + 34
        size = int q.body[b] + 256 * int q.body[b + 1]
        connections[i].cachekey = cachekey q b
        cached = taketicket connections[i].cachekey
      }
      states[i].stream.bank = i
      let result = quic.transport.start states[i] q.body[0..n] q.body[n..a] q.body[a..b] seed[0..seedsize] (monotime ()) (walltime () / 1000000000) cached q.body[offset..offset + size]
      cached = quic.handshake.Ticket { }
      erasebytes seed
      if result != quic.Ok && result != quic.Again then {
        states[i] = quic.transport.State { }
        connectreply (clone q.reply) q.head.op result
        return
      }
      connections[i].live = true
      connections[i].prefixed = q.head.op == quic.ConnectOpen
      connections[i].peer = quic.device.Address { q.port, q.ip }
      connections[i].pending = Some (clone q.reply)
      return
    }
  }
  connectreply (clone q.reply) q.head.op quic.Again
}

fn offer connections ref arr 4 Connection, c int, out wchan std.quic.ConnOffer, events wchan Event -> bool = {
  use std.quic
  let tx, rx = channel arr byte 1
  let put, get = channel quic.StreamOffer 1
  let op = if connections[c].prefixed then quic.ConnectOpen else quic.Connect
  let ack = quic.ConnOffer { head = quic.Header { op, quic.Ok }, out = Some tx, inbox = Some get }
  let sent = select {
    send out ack ok => ok
    default => false
  }
  if sent then {
    connections[c].reply = Some put
    watch connections[c].port c (-1) rx events
  }
  sent
}

fn streamoffer connections ref arr 4 Connection, c int, s int, op std.quic.Op, out wchan std.quic.StreamOffer, events wchan Event -> bool = {
  let tx, rx = channel arr byte 1
  let put, get = channel arr byte 1
  let ack = std.quic.StreamOffer { head = std.quic.Header { op, std.quic.Ok }, out = Some tx, inbox = Some get }
  let sent = select {
    send out ack ok => ok
    default => false
  }
  if sent then {
    connections[c].streams[s].reply = Some put
    watch connections[c].streams[s].port c s rx events
    count = count + 1
    if connections[c].peerclosed then {
      preserve connections c s
      release connections c s
    }
  }
  sent
}

fn release connections ref arr 4 Connection, c int, s int = {
  if connections[c].streams[s].port.gen != 0 then {
    std.quic.transport.release states[c] s
    connections[c].streams[s] = Stream { }
    count = count - 1
  }
}

-- A refused UDP send is a dropped packet. Recovery retransmits.
fn flush connections ref arr 4 Connection, g ref std.quic.device.Grants, c int, now MonoTime -> bool = {
  for _ in 0..10 {
    let p = std.quic.transport.drive states[c] now
    if p.len == 0 then return false
    let _ = std.quic.device.sendpacket g connections[c].peer p
  }
  true
}

fn close connections ref arr 4 Connection, g ref std.quic.device.Grants, c int = {
  for s in 0..connections[c].streams.len { release connections c s }
  std.quic.transport.close states[c]
  let _ = flush connections g c (monotime ())
  states[c] = std.quic.transport.State { }
  connections[c] = Connection { }
}

fn readended d ref Ended -> std.quic.Result = {
  use std.quic
  if d.offset == d.bytes.len then return quic.Result { status = d.last }
  let start = d.offset
  d.offset = quic.streams.minimum d.bytes.len (start + 2048)
  quic.Result { quic.Ok, copy d.bytes[start..d.offset] }
}

-- The reader can already be forwarding a command. Keep its generation
-- and reply direction across reuse of both the connection and stream ID.
fn preserve connections ref arr 4 Connection, c int, s int = {
  use std.quic
  let p = ref connections[c].streams[s]
  if p.port.gen == 0 then return
  let stopped = quic.streams.sendstatus states[c].stream s == quic.StreamReset
  for i in 0..ended.len {
    let d = ref ended[i]
    if d.stream.port.gen != 0 then continue
    loop {
      let r = quic.transport.read states[c] s
      if r.status != quic.Ok then {
        if !stopped && r.status != quic.Eof && r.status != quic.StreamReset && d.bytes.len == 0 then return
        d.last = if r.status == quic.Again then quic.Lost else r.status
        d.stopped = stopped
        break
      }
      for b in r.bytes { push d.bytes b }
    }
    if let job = p.port.reader then d.stream.port.reader = Some job
    if let reply = p.reply then d.stream.reply = Some reply
    d.stream.port.gen = p.port.gen
    let waiting = p.readdeadline != 0
    p = Stream { }
    if waiting then {
      let r = readended d
      if !respond d.stream quic.WaitRead r then {
        ended[i] = Ended { }
        count = count - 1
      }
    }
    return
  }
  assert false
}

-- A first flight written before the address is there is lost and sent again
-- a second later. Nothing is written until the device has a route.
-- On the Mac the host builds its NAT network after the VM starts, which
-- took 9 s on a loaded one, and the DHCP task's DISCOVERs then go out at 0,
-- 1, 3, 7 and 15 s. So until ROUTE_WAIT from the provider's start no
-- connection or lookup ends for want of a route. A route starts their five
-- seconds. After that wait, a connection has five from its request and a
-- lookup five from its start.
const ROUTE_WAIT Duration = 30sec

-- Keep the queued incoming streams for ACCEPT. The peer may
-- have sent its control stream in the same flight as CLOSE.
fn pump connections ref arr 4 Connection, g ref std.quic.device.Grants, routed bool, routeby MonoTime, events wchan Event -> opt MonoTime = {
  let now = monotime ()
  var next = retrydeadline now
  for c in 0..4 {
    if connections[c].live then {
      use std.quic std.quic.transport
      if connections[c].prefixed && states[c].hs.newticket.size > 0 then {
        if states[c].hs.verified then saveticket connections[c].cachekey states[c].hs.newticket
        states[c].hs.newticket = quic.handshake.Ticket { }
      }
      var wait = 0
      if routed then {
        if flush connections g c now then next = earlier next (now + 1ms)
      } else wait = transport.held states[c] now routeby
      let status = transport.status states[c]
      if status != quic.Again then {
        if let out = connections[c].pending then {
          if status == quic.Ok then {
            let hs = ref states[c].hs
            if hs.group == quic.tls.X25519MLKEM768 then {
              let mode = if hs.resumed then "resumed" else "full"
              print "quic: " hs.alpn[0..hs.alpnsize] " X25519MLKEM768 (0x11ec) " mode "\n"
            }
            if !offer connections c out (clone events) then close connections g c
          } else {
            let op = if connections[c].prefixed then quic.ConnectOpen else quic.Connect
            connectreply out op status
            close connections g c
          }
        } else if status != quic.Ok then {
          if !connections[c].peerclosed then {
            for s in 0..connections[c].streams.len {
              preserve connections c s
              release connections c s
            }
          }
          if quic.streams.pendingfrom states[c].stream 1 < 0 && quic.streams.pendingfrom states[c].stream 3 < 0 then close connections g c else if !connections[c].peerclosed then {
            connections[c].peerclosed = true
            connections[c].draininput = true
            states[c] = transport.State { result = quic.Lost, stream = states[c].stream }
          }
        }
      }
      if connections[c].live then {
        let acceptby = connections[c].acceptdeadline
        if acceptby != 0 then {
          let accepted, index = open connections c quic.AcceptUni
          if accepted != quic.Again || now >= acceptby then {
            connections[c].acceptdeadline = 0
            if let out = connections[c].reply then {
              var sent = false
              if accepted == quic.Ok then {
                sent = streamoffer connections c index quic.AcceptUni (clone out) (clone events)
                if !sent then transport.release states[c] index
              } else {
                sent = select {
                  send out quic.StreamOffer { head = quic.Header { quic.AcceptUni, accepted } } ok => ok
                  default => false
                }
              }
              connections[c].reply = Some out
              if !sent then {
                close connections g c
                continue
              }
            }
          } else next = earlier next acceptby
        }
        for s in 0..connections[c].streams.len {
          let until = connections[c].streams[s].readdeadline
          if until != 0 then {
            var r = transport.read states[c] s
            if connections[c].draininput && r.status == quic.Again then r.status = quic.Drained
            if r.status != quic.Again || now >= until then {
              connections[c].streams[s].readdeadline = 0
              if !respond connections[c].streams[s] quic.WaitRead r then release connections c s
            } else next = earlier next until
          }
        }
        let due = ZERO + (if routed then transport.deadline states[c] else wait) * 1ns
        if due > 0 then next = earlier next due
      }
    }
  }
  next
}

-- Bound the aggregate number of Bedrock Channels and reader stacks.
fn open connections ref arr 4 Connection, c int, op std.quic.Op -> std.quic.Status, int = {
  use std.quic
  if connections[c].peerclosed then {
    if op != quic.Accept && op != quic.AcceptUni then return quic.Lost, 0
    if quic.streams.pendingfrom states[c].stream (if op == quic.Accept then 1 else 3) < 0 then return quic.Lost, 0
    if count >= ended.len then return quic.Invalid, 0
  } else if op == quic.AcceptUni && connections[c].draininput then {
    if quic.streams.pendingfrom states[c].stream 3 < 0 then return quic.Drained, 0
    if count >= ended.len then return quic.Invalid, 0
  }
  if count >= ended.len then return quic.Again, 0
  if op == quic.OpenUni || op == quic.AcceptUni then return quic.transport.unistream states[c] (op == quic.AcceptUni)
  if op == quic.Open then return quic.transport.open states[c]
  quic.transport.accept states[c]
}

-- Wake an outstanding accept without ending input. The usual pump
-- still delivers a queued stream before it reports Again.
fn control connections ref arr 4 Connection, c int, e ref Event, events wchan Event -> bool = {
  use std.quic
  if e.size < 8 then return false
  if let h = decode quic.Header e.body[0..8] then {
    if h.op == quic.Interrupt && e.size == 8 && h.status == quic.Ok then {
      if connections[c].acceptdeadline != 0 then connections[c].acceptdeadline = monotime ()
      return true
    }
    if h.op == quic.Drain && e.size == 8 && h.status == quic.Ok then {
      connections[c].draininput = true
      return true
    }
    if h.op == quic.Close then {
      if e.size == 16 && h.status == quic.Ok then {
        let code = load u64 e.body 8
        if code < 0x4000000000000000 then {
          quic.transport.applicationclose states[c] (int code)
          return false
        }
      }
    } else if e.size != 8 || h.op != quic.Open && h.op != quic.Accept && h.op != quic.OpenUni && h.op != quic.AcceptUni then return false
    if connections[c].acceptdeadline != 0 then return false
    if let out = connections[c].reply then {
      var status = quic.Invalid
      var s = -1
      if h.status == quic.Ok && h.op != quic.Close then {
        let result, id = open connections c h.op
        status = result
        s = id
      }
      var sent = false
      if status == quic.Again && h.op == quic.AcceptUni then {
        connections[c].acceptdeadline = monotime () + 200ms
        connections[c].reply = Some (clone out)
        return true
      }
      if status == quic.Ok then {
        assert s >= 0 && s < connections[c].streams.len && connections[c].streams[s].port.gen == 0
        sent = streamoffer connections c s h.op (clone out) events
        if !sent then quic.transport.release states[c] s
      } else {
        sent = select {
          send out quic.StreamOffer { head = quic.Header { h.op, status } } ok => ok
          default => false
        }
      }
      connections[c].reply = Some out
      return sent
    }
  }
  false
}

fn command c int, s int, h ref std.quic.Header, bytes str -> std.quic.Result = {
  use std.quic std.quic.transport
  if h.status != quic.Ok then return quic.Result { status = quic.Invalid }
  if h.op == quic.Write && bytes.len > 0 then return quic.Result { status = transport.write states[c] s bytes }
  if bytes.len == 0 then {
    if h.op == quic.Read || h.op == quic.WaitRead then return transport.read states[c] s
    if h.op == quic.SendStatus then return quic.Result { status = quic.streams.sendstatus states[c].stream s }
    if h.op == quic.Fin then return quic.Result { status = transport.finish states[c] s }
    if h.op == quic.Reset then return quic.Result { status = transport.reset states[c] s }
  }
  quic.Result { status = quic.Invalid }
}

fn respond stream ref Stream, op std.quic.Op, result std.quic.Result -> bool = {
  let n = result.bytes.len
  assert n <= 2048
  var response = arr 2056 byte
  store response 0 std.quic.Header { op, result.status }
  std.blit response[8..8 + n] result.bytes
  if let out = stream.reply then {
    let sent = select {
      send out (copy response[0..8 + n]) ok => ok
      default => false
    }
    stream.reply = Some out
    return sent
  }
  false
}

fn data connections ref arr 4 Connection, c int, s int, e ref Event -> bool = {
  use std.quic
  if e.size < 8 || e.size > 2056 then return false
  if let h = decode quic.Header e.body[0..8] then {
    if h.op == quic.Interrupt then {
      if h.status != quic.Ok || e.size != 8 then return false
      if connections[c].streams[s].readdeadline == 0 then return true
      connections[c].streams[s].readdeadline = 0
      return respond connections[c].streams[s] quic.WaitRead ({ status = quic.Again })
    }
    if connections[c].streams[s].readdeadline != 0 then return false
    var header = h
    var result = command c s header e.body[8..e.size]
    if connections[c].draininput && h.op == quic.WaitRead && result.status == quic.Again then result.status = quic.Drained
    if h.op == quic.WaitRead && result.status == quic.Again then {
      connections[c].streams[s].readdeadline = monotime () + 200ms
      return true
    }
    return respond connections[c].streams[s] h.op result
  }
  false
}

fn handle connections ref arr 4 Connection, g ref std.quic.device.Grants, e ref Event, events wchan Event = {
  let c = e.c
  let s = e.stream
  if s == -1 then {
    if e.gen == connections[c].port.gen && (e.size < 0 || !control connections c e events) then close connections g c
  } else if e.gen == connections[c].streams[s].port.gen then {
    if e.size < 0 || !data connections c s e then release connections c s
  } else for i in 0..ended.len {
    use std.quic
    let d = ref ended[i]
    if e.gen != d.stream.port.gen then continue
    if e.size >= 8 && e.size <= 2056 then if let h = decode quic.Header e.body[0..8] then {
      if h.op == quic.Interrupt && h.status == quic.Ok && e.size == 8 then return
      var r = quic.Result { status = quic.Lost }
      if h.status == quic.Ok && e.size == 8 && (h.op == quic.Read || h.op == quic.WaitRead) then r = readended d
      if h.status == quic.Ok && d.stopped && (e.size == 8 && (h.op == quic.SendStatus || h.op == quic.Fin) || e.size > 8 && h.op == quic.Write) then r.status = quic.StreamReset
      if respond d.stream h.op r then return
    }
    ended[i] = Ended { }
    count = count - 1
    return
  }
}

fn dial lookup ref Lookup, connections ref arr 4 Connection, incoming std.quic.Request = {
  var request = incoming
  if load u32 request.ip 0 != 0 || !valid request then {
    start connections request
    return
  }
  if lookup.count == lookup.requests.len then {
    connectreply (clone request.reply) request.head.op std.quic.Again
    return
  }
  lookup.requests[lookup.count] = Some request
  lookup.count = lookup.count + 1
}

fn dnsfinish lookup ref Lookup, connections ref arr 4 Connection, ip arr 4 byte = {
  var waiting = 0
  for i in 0..lookup.count {
    if let saved = lookup.requests[i] then {
      var req = saved
      if !std.quic.x509.matches lookup.name req.body[0..int req.namesize] then {
        lookup.requests[waiting] = Some req
        waiting = waiting + 1
      } else {
        req.ip = ip
        if load u32 ip 0 != 0 then start connections req else connectreply (clone req.reply) req.head.op std.quic.Lost
      }
    }
  }
  lookup.count = waiting
  trim lookup.name
  lookup.expires = 0
}

-- The first route. What waited for it gets its five seconds from now.
fn unhold lookup ref Lookup, connections ref arr 4 Connection = {
  let now = monotime ()
  for c in 0..4 { if connections[c].live then std.quic.transport.unheld states[c] now }
  if lookup.expires != 0 then lookup.expires = now + 5sec
}

-- Start the oldest remaining name. A failed route request frees all its
-- callers, so there can be at most four attempts in this turn.
fn dnspump lookup ref Lookup, connections ref arr 4 Connection, g ref std.quic.device.Grants, routed bool, routeby MonoTime, next opt MonoTime -> opt MonoTime = {
  use std.quic.device
  if lookup.count == 0 then return next
  let now = monotime ()
  if lookup.expires != 0 && now >= lookup.expires then dnsfinish lookup connections (arr 4 byte)
  while lookup.count > 0 && lookup.expires == 0 {
    if let first = lookup.requests[0] then {
      for i in 0..int first.namesize { push lookup.name first.body[i] }
      lookup.requests[0] = Some first
    }
    var id = arr 2 byte
    if !randombytes id || !device.route g then dnsfinish lookup connections (arr 4 byte) else {
      resolver = device.Address { port = 53 }
      lookup.query = std.quic.dns.question lookup.name id true
      lookup.retry = now
      lookup.expires = now + 5sec
      if !routed && routeby > lookup.expires then lookup.expires = routeby
    }
  }
  if lookup.count == 0 then return next
  var due = lookup.expires
  if load u32 resolver.ip 0 != 0 then {
    if now >= lookup.retry then {
      let _ = device.sendpacket g resolver lookup.query
      lookup.retry = now + 1sec
    }
    if lookup.retry < due then due = lookup.retry
  }
  earlier next due
}

-- RFC 9000 §9: the client discards packets from unknown server addresses.
-- A reset's apparent DCID may match another connection to this server.
-- Linux could not send even a minimum datagram without fragmentation.
fn incoming lookup ref Lookup, connections ref arr 4 Connection, bytes str = {
  use std.quic std.quic.device
  if bytes.len < 8 || bytes.len > 1460 then return
  if let hdr = decode device.Datagram bytes[0..8] then {
    var d = hdr
    if d.kind == 4 && bytes.len == 8 then {
      for c in 0..4 {
        if connections[c].live && device.same connections[c].peer d then {
          states[c].result = quic.Lost
          states[c].closing = false
        }
      }
      return
    }
    if d.kind != 1 || bytes.len == 8 then return
    if lookup.expires != 0 && device.same resolver d then {
      use std.quic.dns
      var ip = arr 4 byte
      let result = dns.answer bytes[8..bytes.len] lookup.query ip
      if result == dns.Ignore then return
      var id = arr 2 byte
      if result == dns.RetryPlain && randombytes id then {
        if id[0] == lookup.query[0] && id[1] == lookup.query[1] then id[0] = id[0] ^ 1
        lookup.query = dns.question lookup.name id false
        lookup.retry = 0
      } else dnsfinish lookup connections (if result == dns.Resolved then ip else arr 4 byte)
      return
    }
    let data = bytes[8..bytes.len]
    var owner = -1
    for c in 0..4 {
      if !connections[c].live || connections[c].draininput || !device.same connections[c].peer d then continue
      if quic.transport.stateless states[c] data then {
        states[c].result = quic.Lost
        states[c].closing = false
        return
      }
      if owner < 0 && quic.transport.owns states[c] data then owner = c
    }
    if owner >= 0 then quic.transport.input states[owner] data (monotime ()) (walltime () / 1000000000)
  }
}

-- Every turn runs both pumps before taking at most one input. Even a
-- continuously ready socket cannot postpone due work. A timeout just
-- starts the next turn when there is no input.
-- Only calls[0] is enabled. After a request give packets first turn.
-- Immediate remote completions need not park. Give local stream
-- readers a turn, then take their waiting rendezvous first.
fn main boot rchan std.quic.device.Grants = {
  var g = try recv boot
  let events, inbox = channel Event
  var calls = arr 2 opt rchan std.quic.Request
  calls[0] = Some (clone g.calls)
  var first = 0
  var burst = 0
  try std.quic.device.route g
  var routed = false
  let routeby = monotime () + ROUTE_WAIT
  var connections = arr 4 Connection
  var lookup = Lookup { }
  loop {
    if burst == 8 then {
      burst = 0
      yield ()
    }
    let transportdue = pump connections g routed routeby (clone events)
    let next = dnspump lookup connections g routed routeby transportdue
    if calls[0] then { } else {
      var live = lookup.count != 0 || count != 0
      for c in 0..4 { live = live || connections[c].live }
      if !live && retry.port.gen == 0 then break
    }
    let call = select {
      recv inbox message => {
        var e = try message
        if e.c == -2 then armclock e else handle connections g e (clone events)
        continue
      }
      recv calls[first] message => message
      recv g.packets message => {
        let pkt = try message
        if pkt.len == 8 && load u16 pkt 0 == 3 then {
          if !routed then unhold lookup connections
          routed = true
          std.blit resolver.ip pkt[4..8]
        } else incoming lookup connections pkt
        first = 0
        burst = burst + 1
        continue
      }
      recv calls[1 - first] message => message
      until next => continue
    }
    if let request = call then {
      var req = request
      if req.head.op == std.quic.WaitRetry then reserveclock req (clone events) else dial lookup connections req
      first = 1
      burst = burst + 1
    } else calls[0] = None
  }
  print "quic: native provider stopped\n"
}
