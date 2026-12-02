-- The vault (docs/vault.md). The one cell that holds the instance key. It
-- seals each item by itself in its persistent root and answers one
-- fixed-size request at a time, on the Channel of the compartment the
-- request acts on. It keeps no access list and has no network Channel.

-- Rows the root holds, compartments served at once, and the items and
-- value bytes of one compartment. The Garden AP client, the first, keeps
-- an identity of at most 528 bytes and two key pairs of 48 bytes each.
const ROWS int = 64

const CLIENTS int = 4
const ITEMS int = 16
const BYTES int = 4096

-- Ways of unlocking the root has room for. A device secret takes one.
const SLOTS int = 4

const VERSION u32 = 1
const DEVICE byte = 1
const DATA byte = 1
const KEY byte = 2
const SEALED int = std.vault.VALUE_MAX + 16

-- The instance key under one way of unlocking, as a LUKS2 key slot is.
type Slot = rec kind byte, salt arr 32 byte, wrapped arr 48 byte

-- An item. owner and name are HMACs, so a row names no cell and no item.
type Row = rec
  used bool,
  kind byte,
  purpose byte,
  size u32,
  owner arr 16 byte,
  name arr 32 byte,
  salt arr 32 byte,
  sealed arr SEALED byte

type Kept = rec version u32, slots arr SLOTS Slot, rows arr ROWS Row

persist kept Kept

-- Waiting holds every request until the unlock source has spoken once.
type State = enum u32 Waiting#0 | Shut#1 | Open#2

global state State = Waiting
global instance arr 32 byte
global device arr 32 byte
global hasdevice bool

type Compartment = rec
  live bool,
  generation u64,
  account bool,
  label buffer 231 byte,
  key arr 32 byte,
  owner arr 16 byte,
  reader opt task int

global compartments arr CLIENTS Compartment
global controller opt task int
global hostreader opt task int

-- Requests wait on the read end until the last holder of this end drops
-- it, at the unlock source's first device secret or with no source at all.
global gate opt wchan bool

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- HMAC-SHA256 (RFC 2104) of a domain label and the data after it. Each
-- use of a key has its own label, so a client's bytes under one never
-- give the output of another.
fn mac key str, label str, data str -> arr 32 byte = {
  assert label.len <= 32 && data.len <= std.vault.VALUE_MAX
  var block = arr 64 byte
  if key.len > 64 then {
    let short = sha256 key
    for i in 0..32 { block[i] = short[i] }
  } else {
    for i in 0..key.len { block[i] = key[i] }
  }
  var inner = buffer 1120 byte
  var outer = buffer 96 byte
  for b in block {
    push inner (b ^ 0x36)
    push outer (b ^ 0x5c)
  }
  for b in label { push inner b }
  for b in data { push inner b }
  let first = sha256 inner
  for b in first { push outer b }
  sha256 outer
}

fn enter c ref Compartment = {
  let domain = if c.account then "garden.vault.compartment.v1\0" else "garden.vault.program.v1\0"
  c.key = mac instance domain c.label
  let tag = mac c.key "garden.vault.owner.v1\0" ""
  for i in 0..16 { c.owner[i] = tag[i] }
}

fn opened = {
  state = Open
  for i in 0..CLIENTS { if compartments[i].live then enter compartments[i] }
}

-- AES-256-GCM under a key used for one row. The nonce is constant.
fn cipher key str, salt str -> std.ap.crypto.Keys = {
  let secret = mac key "garden.vault.item.v1\0" salt
  std.ap.crypto.Keys { std.ap.crypto.schedule secret }
}

fn bound name str, kind byte, purpose byte -> buffer 64 byte = {
  var data = buffer 64 byte
  for b in "garden.vault.item.v1\0" { push data b }
  for b in name { push data b }
  push data kind
  push data purpose
  data
}

fn seal c ref Compartment, row ref Row, plain str = {
  assert randombytes row.salt[0..32]
  var keys = cipher c.key row.salt
  for i in 0..plain.len { row.sealed[i] = plain[i] }
  assert std.ap.crypto.seal keys 1 (bound row.name row.kind row.purpose) row.sealed[0..plain.len + 16]
  row.size = u32 plain.len
}

-- A row copied under another name, or with its kind or use changed, fails
-- the tag. The row keeps its bytes either way.
fn unseal c ref Compartment, row ref Row, out view byte -> bool = {
  let n = int row.size
  if n > std.vault.VALUE_MAX || out.len < n then return false
  var keys = cipher c.key row.salt
  var body = arr SEALED byte
  for i in 0..n + 16 { body[i] = row.sealed[i] }
  if !std.ap.crypto.open keys 1 (bound row.name row.kind row.purpose) body[0..n + 16] then return false
  for i in 0..n { out[i] = body[i] }
  true
}

fn nametag c ref Compartment, name str -> arr 32 byte = mac c.key "garden.vault.name.v1\0" name

fn find c ref Compartment, tag str -> int = {
  for i in 0..ROWS {
    if kept.rows[i].used && same kept.rows[i].owner c.owner && same kept.rows[i].name tag then return i
  }
  -1
}

-- One commit: the row is whole on disk or the earlier one still is.
fn store c ref Compartment, name str, kind byte, purpose byte, plain str, replace bool -> std.vault.Status = {
  use std.vault
  if name.len == 0 then return vault.Invalid
  let tag = nametag c name
  var place = find c tag
  var items = 0
  var bytes = 0
  var free = -1
  for i in 0..ROWS {
    if !kept.rows[i].used then {
      if free < 0 then free = i
    } else if same kept.rows[i].owner c.owner then {
      items = items + 1
      bytes = bytes + int kept.rows[i].size
    }
  }
  if place >= 0 then {
    if !replace || kept.rows[place].kind != kind then return vault.Exists
    bytes = bytes - int kept.rows[place].size
  } else {
    if items >= ITEMS || free < 0 then return vault.Full
    place = free
  }
  if bytes + plain.len > BYTES then return vault.Full
  var row = Row { used = true, kind = kind, purpose = purpose, owner = c.owner, name = tag }
  seal c row plain
  kept.rows[place] = row
  commit kept
  vault.Ok
}

-- An item of another kind or use is absent to this read.
fn read c ref Compartment, name str, kind byte, purpose byte, out ref buffer std.vault.VALUE_MAX byte -> std.vault.Status = {
  use std.vault
  if name.len == 0 then return vault.Invalid
  let place = find c (nametag c name)
  if place < 0 then return vault.Absent
  if kept.rows[place].kind != kind || kept.rows[place].purpose != purpose then return vault.Absent
  var plain = arr vault.VALUE_MAX byte
  if !unseal c kept.rows[place] plain then return vault.Damaged
  trim out
  for i in 0..int kept.rows[place].size { push out plain[i] }
  vault.Ok
}

fn forget c ref Compartment, name str -> std.vault.Status = {
  if name.len == 0 then return std.vault.Invalid
  let place = find c (nametag c name)
  if place < 0 then return std.vault.Absent
  kept.rows[place] = Row { }
  commit kept
  std.vault.Ok
}

fn purposeof u std.vault.Use -> byte = byte (u32 u)

-- HKDF-SHA256 with one block of output (RFC 5869 sections 2.2 and 2.3).
fn expand c ref Compartment, q ref std.vault.Request -> std.vault.Status = {
  use std.vault
  if q.purpose == vault.Plain then return vault.Invalid
  var source = buffer vault.VALUE_MAX byte
  let found = read c q.name KEY (purposeof vault.Derives) source
  if found != vault.Ok then return found
  let prk = mac q.data "" source
  var info = buffer 257 byte
  for b in q.info { push info b }
  push info 1
  let okm = mac prk "" info
  store c q.to KEY (purposeof q.purpose) okm false
}

fn serve c ref Compartment, q ref std.vault.Request -> std.vault.Reply = {
  use std.vault
  var reply = vault.Reply { serial = q.serial, status = vault.Invalid }
  if state != Open then {
    reply.status = vault.Locked
    return reply
  }
  match q.op {
    vault.Put => reply.status = store c q.name DATA 0 q.data true
    vault.Get => reply.status = read c q.name DATA 0 reply.data
    vault.Keep => {
      let n = q.data.len
      if q.purpose == vault.Signs && n == vault.SEED || q.purpose == vault.Derives && n >= vault.SECRET_MIN && n <= vault.SECRET_MAX then {
        reply.status = store c q.name KEY (purposeof q.purpose) q.data false
      }
    }
    vault.Sign => {
      var seed = buffer vault.VALUE_MAX byte
      reply.status = read c q.name KEY (purposeof vault.Signs) seed
      if reply.status == vault.Ok then {
        let signature = sign.signature seed q.data
        for b in signature { push reply.data b }
      }
    }
    vault.Derive => {
      var secret = buffer vault.VALUE_MAX byte
      reply.status = read c q.name KEY (purposeof vault.Derives) secret
      if reply.status == vault.Ok then {
        let derived = mac secret "" q.data
        for b in derived { push reply.data b }
      }
    }
    vault.Expand => reply.status = expand c q
    vault.Forget => reply.status = forget c q.name
    vault.Deposit => { }
    vault.Reset => { }
  }
  reply
}

fn slotcipher slot ref Slot -> std.ap.crypto.Keys = {
  let key = mac device "garden.vault.slot.v1\0" slot.salt
  std.ap.crypto.Keys { std.ap.crypto.schedule key }
}

fn slotbound slot ref Slot -> buffer 32 byte = {
  var data = buffer 32 byte
  for b in "garden.vault.slot.v1\0" { push data b }
  push data slot.kind
  data
}

fn wrap slot ref Slot = {
  slot.kind = DEVICE
  assert randombytes slot.salt[0..32]
  var keys = slotcipher slot
  for i in 0..32 { slot.wrapped[i] = instance[i] }
  assert std.ap.crypto.seal keys 1 (slotbound slot) slot.wrapped[0..48]
}

fn unwrap slot ref Slot -> bool = {
  var keys = slotcipher slot
  var body = slot.wrapped
  if !std.ap.crypto.open keys 1 (slotbound slot) body[0..48] then return false
  for i in 0..32 { instance[i] = body[i] }
  true
}

-- A new instance key under the device secret held, and no item.
fn fresh -> std.vault.Status = {
  if !hasdevice then return std.vault.Locked
  kept = Kept { version = VERSION }
  assert randombytes instance[0..32]
  wrap kept.slots[0]
  commit kept
  opened ()
  std.vault.Ok
}

-- A secret that opens no slot stays held, for a reset the person asks for.
fn unlock secret str = {
  if state == Open then return
  for i in 0..32 { device[i] = secret[i] }
  hasdevice = true
  state = Shut
  if kept.version == 0 then {
    let _ = fresh ()
    return
  }
  if kept.version != VERSION then return
  for i in 0..SLOTS {
    if kept.slots[i].kind == DEVICE && unwrap kept.slots[i] then {
      opened ()
      return
    }
  }
}

-- The account's compartment gains a key item kept to derive.
fn deposit name str, secret str -> std.vault.Status = {
  use std.vault
  if state != Open then return vault.Locked
  if secret.len < vault.SECRET_MIN || secret.len > vault.SECRET_MAX then return vault.Invalid
  for i in 0..CLIENTS {
    if compartments[i].live && compartments[i].account then {
      return store compartments[i] name KEY (purposeof vault.Derives) secret false
    }
  }
  vault.Invalid
}

fn govern q ref std.vault.Request -> std.vault.Reply = {
  var reply = std.vault.Reply { serial = q.serial, status = std.vault.Invalid }
  if q.op == std.vault.Reset then reply.status = fresh () else if q.op == std.vault.Deposit then reply.status = deposit q.name q.data
  reply
}

-- The unlock source's records: a big-endian length, then a kind, a tag of
-- four bytes and a body. Each is answered on the port with 0, 6, the kind,
-- a Status and the tag, so a sender knows which of its records an answer
-- is for. A device secret's body is its 32 bytes, and its answer is Ok
-- when that secret opens this vault, also when the vault is open already:
-- a tool must not take another secret for the one that opened it. An
-- empty body says the host has no secret, and the vault stays locked. A
-- deposit's body is a name's length, the name and the secret: a headless
-- enrollment's account key.
const PORT_DEVICE byte = 1

const PORT_DEPOSIT byte = 2
const PORT_RECORD_MAX int = 200

fn hostrecord record str -> std.vault.Status = {
  use std.vault
  if record.len < 5 then return vault.Invalid
  let body = record[5..record.len]
  if record[0] == PORT_DEVICE && body.len == 32 then {
    if state == Open then return if same body device[0..32] then vault.Ok else vault.Locked
    unlock body
    return if state == Open then vault.Ok else vault.Locked
  }
  if record[0] == PORT_DEVICE && body.len == 0 then {
    if state == Waiting then state = Shut
    return vault.Locked
  }
  if record[0] == PORT_DEPOSIT && body.len > 1 then {
    let n = int body[0]
    if n >= 1 && n <= vault.NAME_MAX && body.len > 1 + n then return deposit body[1..1 + n] body[1 + n..body.len]
  }
  vault.Invalid
}

fn host inbox rchan arr byte, out wchan arr byte -> int = {
  var carry = buffer 512 byte
  for chunk in inbox {
    if chunk.len == 0 || chunk.len > 512 - carry.len then {
      trim carry
      continue
    }
    for b in chunk { push carry b }
    loop {
      if carry.len < 3 then break
      let n = int carry[0] * 256 + int carry[1]
      if n < 1 || n > PORT_RECORD_MAX then {
        trim carry
        break
      }
      if carry.len < n + 2 then break
      var answer = arr 8 byte
      answer[1] = 6
      answer[2] = carry[2]
      answer[3] = byte (u32 (hostrecord carry[2..n + 2]))
      if n >= 5 then { for i in 0..4 { answer[4 + i] = carry[3 + i] } }
      if answer[2] == PORT_DEVICE then gate = None
      var rest = buffer 512 byte
      for i in n + 2..carry.len { push rest carry[i] }
      trim carry
      for b in rest { push carry b }
      let _ = send out (copy answer[0..8])
    }
  }
  if state == Waiting then state = Shut
  gate = None
  0
}

fn client slot int, generation u64, inbox rchan arr byte, out wchan arr byte, opening rchan bool -> int = {
  let _ = recv opening
  for packet in inbox {
    if compartments[slot].generation != generation then return 0
    var reply = std.vault.Reply { status = std.vault.Invalid }
    if let decoded = decode std.vault.Request packet then {
      var q = decoded
      reply = serve compartments[slot] q
    }
    if !send out (encode reply) then break
  }
  if compartments[slot].generation == generation then compartments[slot].live = false
  0
}

fn control inbox rchan arr byte, out wchan arr byte, opening rchan bool -> int = {
  let _ = recv opening
  for packet in inbox {
    var reply = std.vault.Reply { status = std.vault.Invalid }
    if let decoded = decode std.vault.Request packet then {
      var q = decoded
      reply = govern q
    }
    if !send out (encode reply) then break
  }
  0
}

-- Init's messages (apps/init.c, struct vault_grant). The first says
-- whether an unlock source exists, and carries its port's Channel.
const GRANT_PORT int = 1

const GRANT_ACCOUNT int = 2
const GRANT_CONTROL int = 3
const GRANT_END int = 4
const GRANT_ERASE int = 5
const GRANT_PROGRAM int = 6

type Grant = rec
  kind int,
  slot int,
  tx opt wchan arr byte,
  rx opt rchan arr byte,
  label arr 232 byte

fn admit g ref Grant, opening rchan bool = {
  let account = g.kind == GRANT_ACCOUNT
  let slot = if account then 0 else g.slot
  if slot < 0 || slot >= CLIENTS || compartments[slot].live then return
  var n = 0
  while n < 231 && g.label[n] != 0 { n = n + 1 }
  if n == 0 then return
  if let tx = g.tx then if let rx = g.rx then {
    let generation = compartments[slot].generation + 1
    compartments[slot] = Compartment { live = true, account = account, generation = generation }
    for i in 0..n { push compartments[slot].label g.label[i] }
    if state == Open then enter compartments[slot]
    compartments[slot].reader = Some (go client slot generation rx tx opening)
  }
}

-- Init retires the inactive label before its heap and store can be reused.
-- The AP compartment uses a different key derivation even if a boot changes roles.
fn erase g ref Grant -> int = {
  if state != Open then return -7
  var c = Compartment { }
  for b in g.label {
    if b == 0 then break
    push c.label b
  }
  if c.label.len == 0 then return -1
  for i in 0..CLIENTS {
    if compartments[i].live && !compartments[i].account && same compartments[i].label c.label then return -7
  }
  enter c
  var dirty = false
  for i in 0..ROWS {
    if kept.rows[i].used && same kept.rows[i].owner c.owner then {
      kept.rows[i] = Row { }
      dirty = true
    }
  }
  if dirty then commit kept
  0
}

-- Every grant after the first: a client's compartment, or Home's control
-- Channel, which a new Home replaces.
fn grants boot rchan Grant, waiting rchan bool = {
  for grant in boot {
    var g = grant
    if g.kind == GRANT_ACCOUNT || g.kind == GRANT_PROGRAM then admit g (clone waiting) else if g.kind == GRANT_END then {
      if g.slot >= 0 && g.slot < CLIENTS then {
        let generation = compartments[g.slot].generation + 1
        compartments[g.slot] = Compartment { generation = generation }
      }
    } else if g.kind == GRANT_ERASE then {
      if let tx = g.tx then { let _ = send tx (encode (erase g)) }
    } else if g.kind == GRANT_CONTROL then {
      if let tx = g.tx then if let rx = g.rx then controller = Some (go control rx tx (clone waiting))
    }
  }
}

fn main = {
  let _, boot = endpoint Grant
  let opening, waiting = channel bool
  var source = try recv boot
  var sourced = false
  gate = Some opening
  if source.kind == GRANT_PORT then if let tx = source.tx then if let rx = source.rx then {
    hostreader = Some (go host rx tx)
    sourced = true
  }
  if !sourced then {
    state = Shut
    gate = None
  }
  grants boot waiting
}
