-- Paired filesystem transport. Init grants two duplex endpoints. Only
-- the owner knows the local grant and can publish a complete group.
type Boot = rec
  first int,
  second int,
  port opt cap Mailbox,
  owner opt cap Mailbox

type Link = rec tx wchan arr byte, rx rchan arr byte
type Port = rec link Link, pos int, pending arr byte

fn refuse = {
  write "fspeer: refused\n"
  exit 1
}

fn open device cap Mailbox -> Link = {
  let tx, rx = std.mailbox.open device
  var checked = rx
  if !std.mailbox.valid checked then refuse ()
  Link { tx, checked }
}

fn exchange owner ref Link, q peer.Frame -> peer.Frame = {
  if send owner.tx (encode q) then {
    if let bytes = recv owner.rx then { if let reply = decode peer.Frame bytes then return reply }
  }
  refuse ()
  peer.Frame { }
}

fn local owner ref Link, q peer.Frame -> peer.Frame = {
  let reply = exchange owner q
  if reply.op != 0 then refuse ()
  reply
}

-- Control bytes cannot occur in escaped data or in a nibble of a mount
-- epoch. A reboot can truncate either an escape or a control message.
const RESTART byte = 253

const READY byte = 254
const ESC byte = 255

global epochid arr 32 byte
global ids arr 64 byte

fn emit p ref Port, data str = { if std.mailbox.submit p.link.tx data < 0 then refuse () }

fn signal p ref Port, kind byte = {
  var packet = arr 65 byte
  packet[0] = kind
  store packet 1 epochid
  if kind == READY then {
    for i in 0..32 { packet[33 + i] = ids[i] }
    emit p packet
  } else emit p packet[0..33]
}

fn put p ref Port, data str = {
  var packet = arr 4000 byte
  var n = 0
  for c in data {
    if n >= packet.len - 1 then {
      emit p packet[0..n]
      n = 0
    }
    if c >= RESTART then {
      packet[n] = ESC
      n = n + 1
      packet[n] = c - RESTART
    } else packet[n] = c
    n = n + 1
  }
  if n > 0 then emit p packet[0..n]
}

fn one p ref Port -> byte = {
  if p.pos == p.pending.len then {
    if let bytes = recv p.link.rx then {
      if bytes.len == 0 then refuse ()
      p.pending = bytes
      p.pos = 0
    } else refuse ()
  }
  let c = p.pending[p.pos]
  p.pos = p.pos + 1
  c
}

fn wirebyte p ref Port -> byte = {
  var c = one p
  while c == RESTART || c == READY {
    let n = if c == READY then 64 else 32
    var i = 0
    while i < n {
      let digit = one p
      if digit == RESTART || digit == READY then {
        c = digit
        break
      }
      if digit > 15 then refuse ()
      ids[i] = digit
      i = i + 1
    }
    if i == n then break
  }
  c
}

-- Ignore a stale stream until the other end echoes this mount's epoch.
fn connect p ref Port = {
  signal p RESTART
  loop {
    let c = wirebyte p
    if c == RESTART then signal p READY
    if c == READY && blobs.same ids[32..64] epochid then {
      signal p READY
      return
    }
  }
}

-- False restarts both passes from a fresh owner inventory.
fn read p ref Port, dst view byte -> bool = {
  var escaped = false
  var n = 0
  while n < dst.len {
    let c = wirebyte p
    if c == RESTART then {
      signal p READY
      return false
    }
    if c == READY then continue
    if escaped then {
      if c > ESC - RESTART then refuse ()
      dst[n] = c + RESTART
      escaped = false
    } else if c == ESC then {
      escaped = true
      continue
    } else dst[n] = c
    n = n + 1
  }
  true
}

-- Inventory keys sort by unsigned big-endian serial, then record hash.
type Key = arr 40 byte

type Item = rec key Key, slot int, size int

global items buffer GENERATIONS Item
global wants buffer GENERATIONS Key
global wire arr std.kvts.FRAME_MAX byte

fn inventory owner ref Link, pass int = {
  trim items
  trim wants
  let root = local owner { index = pass }
  for i in 0..16 {
    epochid[2 * i] = root.data[i] >> 4
    epochid[2 * i + 1] = root.data[i] & 15
  }
  if std.kvts.reset root.digest < 0 then refuse ()
  var start = 0
  loop {
    let row = local owner { op = 1, index = start }
    if row.index == -1 then break
    if items.len >= GENERATIONS || row.index < 1 || row.index > GENERATIONS || row.offset < start || row.offset >= GENERATIONS || row.size < 1 || row.size > peer.MAX then refuse ()
    var k = arr 40 byte
    var serial = u64 row.index
    for i in 0..8 {
      k[7 - i] = byte (serial & 255)
      serial = serial >> 8
    }
    store k 8 row.digest
    if std.kvts.insert k < 0 then refuse ()
    push items Item { k, row.offset, row.size }
    start = row.offset + 1
  }
}

fn compare p ref Port, pulling bool -> bool = {
  use std.kvts
  if kvts.begin pulling < 0 then refuse ()
  loop {
    let event, count = kvts.next wire
    match event {
      kvts.DONE => return true
      kvts.OUTPUT => put p wire[0..count]
      kvts.KEY => {
        if wants.len >= GENERATIONS || count != 40 then refuse ()
        var k = arr 40 byte
        for i in 0..k.len { k[i] = wire[i] }
        push wants k
      }
      kvts.INPUT => {
        if !read p wire[0..4] then return false
        let size = int (load u32 wire 0)
        if size < 8 || size > wire.len then refuse ()
        if !read p wire[4..size] then return false
        if kvts.feed wire[0..size] < 0 then refuse ()
      }
      _ => refuse ()
    }
  }
  false
}

fn expect p ref Port, ack byte -> bool = {
  var answer = arr 1 byte
  if !read p answer then return false
  if answer[0] != ack then refuse ()
  true
}

-- Only acknowledge the last part after the owner has published it.
fn take p ref Port, owner ref Link, k Key -> bool = {
  var serial = u64 0
  for i in 0..8 { serial = serial << 8 | u64 k[i] }
  if serial == 0 || serial > u64 GENERATIONS then refuse ()
  put p k
  var header = arr 4 byte
  if !read p header then return false
  let size = int (load u32 header 0)
  if size < 1 || size > peer.MAX then refuse ()
  var digest = arr 32 byte
  for i in 0..digest.len { digest[i] = k[8 + i] }
  let _ = local owner { op = 3, index = int serial, size = size, digest = digest }
  var off = 0
  while off < size {
    let n = if size - off < peer.PART then size - off else peer.PART
    var q = peer.Frame { op = 4, offset = off, size = n }
    if !read p q.data[0..n] then return false
    let _ = local owner q
    off = off + n
    if off == size && (exchange owner { op = 5 }).op != 0 then {
      put p "N"
      refuse ()
    }
    put p "A"
  }
  true
}

fn offer p ref Port, owner ref Link, item Item -> bool = {
  put p (encode (u32 item.size))
  var off = 0
  while off < item.size {
    let part = local owner { op = 2, index = item.slot, offset = off }
    if part.size < 1 || part.size > peer.PART || part.size > item.size - off then refuse ()
    put p part.data[0..part.size]
    off = off + part.size
    if !expect p "A"[0] then return false
  }
  true
}

fn transfer p ref Port, owner ref Link, pulling bool -> bool = {
  write "fspeer: inventory ready\n"
  if !compare p pulling then return false
  let end = arr 40 byte
  if pulling then {
    for k in wants { if !take p owner k then return false }
    put p end
    return expect p "E"[0]
  }
  for i in 0..GENERATIONS + 1 {
    var k = arr 40 byte
    if !read p k then return false
    if blobs.same k end then {
      put p "E"
      return true
    }
    var j = 0
    while j < items.len && !blobs.same items[j].key k { j = j + 1 }
    if j == items.len || i == GENERATIONS then refuse ()
    if !offer p owner items[j] then return false
  }
  false
}

fn main = {
  let _, boots = endpoint Boot
  var b = try recv boots
  if b.first != 0 && b.first != 1 || b.second != -1 && b.second != 1 - b.first then refuse ()
  let device = b.port
  let service = b.owner
  var p = Port { link = open (try device) }
  var owner = open (try service)
  inventory owner 0
  connect p
  loop {
    if transfer p owner (b.first == 1) then {
      if b.second < 0 then break
      inventory owner 1
      if transfer p owner (b.second == 1) then break
    }
    write "fspeer: peer restarted\n"
    inventory owner 0
  }
  write "fspeer: sync complete\n"
}
