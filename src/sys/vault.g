-- The vault (docs/vault.md). The one cell that holds the instance key. It
-- seals each item by itself in its persistent root and answers one
-- fixed-size request at a time, on the Channel of the compartment the
-- request acts on. It keeps no access list and has no network Channel.

-- Rows the root holds, compartments served at once, and the items and
-- value bytes of one compartment. The Garden AP client, the first, keeps
-- an identity of at most 528 bytes and two key pairs of 48 bytes each.
const ROWS int = 64

const PROGRAM_SLOTS int = 4
const CLIENTS int = PROGRAM_SLOTS + 1
const ITEMS int = 16

-- One owner, writer and recipient, plus generated and imported epoch slots
-- for every retained policy in the mounted filesystem.
const FS_ITEMS int = 3 + 2 * 17

const BYTES int = 4096

-- Ways of unlocking the root has room for. A device secret takes one.
const SLOTS int = 4

const VERSION u32 = 1

-- The new wrapped key and empty rows are durable. Old child cleanup remains.
const RESETTING u32 = 0x80000001

const DEVICE byte = 1
const DATA byte = 1
const KEY byte = 2

-- The kind is authenticated with the row. Only the control or host
-- deposit path can produce an account credential eligible for the tier.
const DEPOSITED byte = 3

const MEMBERSHIP byte = 4
const DUAL_ACCOUNT byte = 5
const MEMBERSHIP_VERSION u32 = 2
const ACCOUNT_VERSION u32 = 3
const TIER_SALT str = "garden.vault.account-tier.v1"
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

type Kept = rec
  version u32,
  slots arr SLOTS Slot,
  rows arr ROWS Row,
  filesystem arr FS_ITEMS Row

persist kept Kept

-- Waiting holds every request until the unlock source has spoken once.
type State = enum#u32 Waiting#0 | Shut#1 | Open#2

global state State = Waiting
global instance arr 32 byte
global device arr 32 byte
global hasdevice bool

type Compartment = rec
  live bool,
  generation u64,
  account bool,
  filesystem bool,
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

-- The built-in AP profile waits for this writer to close if the first
-- unlock failed. Opening the vault a second time needs no host AP message.
global openwake opt wchan arr byte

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
  let domain = if c.account then "garden.vault.compartment.v1\0" else if c.filesystem then "garden.vault.filesystem.v1\0" else "garden.vault.program.v1\0"
  c.key = mac instance domain c.label
  let tag = mac c.key "garden.vault.owner.v1\0" ""
  for i in 0..16 { c.owner[i] = tag[i] }
}

-- An older vault can reset the instance while preserving unknown record
-- fields. Version 1 has no filesystem items under its instance key.
fn opened = {
  if kept.version == VERSION then { for i in 0..FS_ITEMS { kept.filesystem[i] = Row { } } }
  state = Open
  for i in 0..CLIENTS { if compartments[i].live then enter compartments[i] }
  if ready () != std.vault.Ok then {
    openwake = None
    return
  }
  if retirement.pending then {
    var account = Compartment { account = true, label = retirement.label }
    enter account
    let _ = completeout account
  }
  tier.unavailable = tier.restore ()
  openwake = None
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

fn itemrows c ref Compartment -> view Row = {
  if c.filesystem then return kept.filesystem[0..FS_ITEMS]
  kept.rows[0..ROWS]
}

fn find c ref Compartment, tag str -> int = {
  let rows = itemrows c
  for i in 0..rows.len {
    if rows[i].used && same rows[i].owner c.owner && same rows[i].name tag then return i
  }
  -1
}

-- Only ordinary program compartments can mark or look up account-wide items.
fn accountsync c ref Compartment -> bool = !c.account && !c.filesystem

-- One commit: the row is whole on disk or the earlier one still is.
fn storelocal c ref Compartment, name str, kind byte, purpose byte, plain str, replace bool -> std.vault.Status = {
  let result = stagerow c name kind purpose plain replace
  if result == std.vault.Ok then {
    commit kept
    tier.budgets ()
  }
  result
}

-- Stage a validated row. A first confirmation journals the sealed row
-- before committing it, so device unlock can also finish creating its tier.
fn stagerow c ref Compartment, name str, kind byte, purpose byte, plain str, replace bool -> std.vault.Status = {
  use std.vault
  if name.len == 0 then return vault.Invalid
  var rows = itemrows c
  let tag = nametag c name
  var place = find c tag
  var items = 0
  var bytes = 0
  var free = -1
  for i in 0..rows.len {
    if !rows[i].used then {
      if free < 0 then free = i
    } else if same rows[i].owner c.owner then {
      items = items + 1
      bytes = bytes + int rows[i].size
    }
  }
  if accountsync c && !tier.active && tier.locator.phase != 0 then return tier.unavailable
  if tier.active && accountsync c then {
    var remote = tier.compartment c.label
    var existing = Row { }
    let found = tier.fetch remote name existing
    if found == vault.Ok then return vault.Exists
    if found != vault.Absent then return found
    let count, size = std.replica.usage remote.owner
    if count < 0 then return vault.Damaged
    items = items + count
    bytes = bytes + size - count * tier.OVERHEAD
  }
  if place >= 0 then {
    if !replace || rows[place].kind != kind then return vault.Exists
    bytes = bytes - int rows[place].size
  } else {
    let limit = if c.filesystem then FS_ITEMS else ITEMS
    if items >= limit || free < 0 then return vault.Full
    place = free
  }
  if bytes + plain.len > BYTES then return vault.Full
  var row = Row { used = true, kind = kind, purpose = purpose, owner = c.owner, name = tag }
  seal c row plain
  rows[place] = row
  if kind == DUAL_ACCOUNT then kept.version = ACCOUNT_VERSION else if kept.version == VERSION && (c.filesystem || kind == MEMBERSHIP) then kept.version = MEMBERSHIP_VERSION
  vault.Ok
}

-- An item of another kind or use is absent to this read.
fn read c ref Compartment, name str, kind byte, purpose byte, out ref buffer std.vault.VALUE_MAX byte -> std.vault.Status = {
  if name.len == 0 then return std.vault.Invalid
  let place = find c (nametag c name)
  if place < 0 then return tier.lookup c name kind purpose out
  let rows = itemrows c
  let stored = rows[place].kind
  if stored == DUAL_ACCOUNT && c.account && (kind == KEY || kind == DEPOSITED) && purpose == purposeof std.vault.Derives then return classicalpart c rows[place] out
  if stored != kind && !(kind == KEY && stored == DEPOSITED) || rows[place].purpose != purpose then return std.vault.Absent
  readrow c rows[place] out
}

-- Existing tier and Ed25519 derivations use the 16-byte account secret.
fn classicalpart c ref Compartment, row ref Row, out ref buffer std.vault.VALUE_MAX byte -> std.vault.Status = {
  use std.vault
  var encoded = buffer vault.VALUE_MAX byte
  let found = readrow c row encoded
  if found != vault.Ok then return found
  let valid = std.account.dualkey encoded && row.purpose == purposeof vault.Derives
  if valid then {
    trim out
    for b in encoded[20..36] { push out b }
  }
  erasebytes encoded[0..encoded.len]
  if valid then vault.Ok else vault.Damaged
}

fn readrow c ref Compartment, row ref Row, out ref buffer std.vault.VALUE_MAX byte -> std.vault.Status = {
  var plain = arr std.vault.VALUE_MAX byte
  if !unseal c row plain then return std.vault.Damaged
  trim out
  for i in 0..int row.size { push out plain[i] }
  std.vault.Ok
}

fn forget c ref Compartment, name str -> std.vault.Status = {
  if name.len == 0 then return std.vault.Invalid
  let place = find c (nametag c name)
  if place < 0 then return tier.remove c name
  var rows = itemrows c
  rows[place] = Row { }
  commit kept
  tier.budgets ()
  std.vault.Ok
}

-- Candidate cleanup runs after any durable replacement has settled. Check
-- the sealed identity here, in the same request that removes the item.
fn forgetunused c ref Compartment, name str -> std.vault.Status = {
  use std.vault
  for i in 1..std.account.KEYSLOTS + 1 {
    let slot = byte i
    if same name (std.account.keyname slot) || same name (std.account.signername slot) then {
      var saved = buffer vault.VALUE_MAX byte
      let found = read c "identity" DATA 0 saved
      if found == vault.Ok && saved.len >= 2 && saved[1] == slot then return vault.Exists
      if found != vault.Ok && found != vault.Absent && found != vault.Damaged then return found
      return forget c name
    }
  }
  vault.Invalid
}

fn purposeof u std.vault.Use -> byte = byte (u32 u)

-- HMAC pads every short key to a block with zero bytes and hashes a
-- long key first. Compare effective keys so another encoding of the
-- reserved HKDF salt cannot reach the internal derivation.
fn tiersalt salt str -> bool = {
  if salt.len > 64 then return shorttiersalt (sha256 salt)
  shorttiersalt salt
}

fn shorttiersalt salt str -> bool = {
  if salt.len < TIER_SALT.len || !same salt[0..TIER_SALT.len] TIER_SALT then return false
  for i in TIER_SALT.len..salt.len { if salt[i] != 0 then return false }
  true
}

-- HKDF-SHA256 with one block of output (RFC 5869 sections 2.2 and 2.3).
fn expand c ref Compartment, q ref std.vault.Request -> std.vault.Status = {
  use std.vault
  if q.purpose == vault.Plain || tiersalt q.data then return vault.Invalid
  var source = buffer vault.VALUE_MAX byte
  let found = read c q.name KEY (purposeof vault.Derives) source
  if found != vault.Ok then return found
  let okm = expandkey source q.data q.info
  storelocal c q.to KEY (purposeof q.purpose) okm false
}

fn expandkey secret str, salt str, label str -> arr 32 byte = {
  let prk = mac salt "" secret
  var info = buffer 257 byte
  for b in label { push info b }
  push info 1
  mac prk "" info
}

fn keepitem c ref Compartment, q ref std.vault.Request, marked bool -> std.vault.Status = {
  use std.vault
  let n = q.data.len
  if !(q.purpose == vault.Signs && n == vault.SEED || q.purpose == vault.Derives && n >= vault.SECRET_MIN && n <= vault.SECRET_MAX) then return vault.Invalid
  if marked then return tier.writeitem c q.name KEY (purposeof q.purpose) q.data
  storelocal c q.name KEY (purposeof q.purpose) q.data false
}

-- AP can learn the committed replacement while its old child is busy.
-- Signing, ordinary items and a successful sign-out still wait for cleanup.
fn serve c ref Compartment, q ref std.vault.Request -> std.vault.Reply = {
  use std.vault
  var reply = vault.Reply { serial = q.serial, status = vault.Invalid }
  let available = ready ()
  if available != vault.Ok then {
    reply.status = available
    return reply
  }
  if retirement.pending then {
    var account = Compartment { account = true, label = retirement.label }
    enter account
    if c.account && same c.label retirement.label && q.op == vault.Get && same q.name "identity" && retirement.replacement.used then {
      reply.status = vault.Damaged
      let row = ref retirement.replacement
      if row.kind == DATA && same row.name (nametag c "identity") then reply.status = readrow c row reply.data
      let _ = completeout account
      return reply
    }
    if !completeout account then {
      reply.status = vault.Full
      return reply
    }
  }
  if !c.account && !tier.active then tier.unavailable = tier.restore ()
  match q.op {
    vault.Put => {
      if !c.account || !tier.active || !same q.name "identity" then reply.status = storelocal c q.name DATA 0 q.data true
    }
    vault.PutAccount => reply.status = tier.writeitem c q.name DATA 0 q.data
    vault.Get => reply.status = read c q.name DATA 0 reply.data
    vault.Keep => reply.status = keepitem c q false
    vault.KeepAccount => reply.status = keepitem c q true
    vault.SignAccount => { }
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
    vault.Forget => {
      if c.account && tier.active && (same q.name "identity" || same q.name (std.account.keyname tier.slot) || same q.name (std.account.signername tier.slot)) then reply.status = signout c else reply.status = forget c q.name
    }
    vault.ForgetUnused => { if c.account then reply.status = forgetunused c q.name }
    vault.Confirm => { if c.account then reply.status = confirm c q }
    vault.SelectAccount => { if c.account then reply.status = tier.publish tier.ports c q }
    vault.SignOut => { if c.account then reply.status = signout c }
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

-- Finish an authorized reset before interpreting anything from the old
-- instance. A refusal leaves the new wrapped instance and marker on disk.
fn ready -> std.vault.Status = {
  if state != Open then return std.vault.Locked
  if kept.version == RESETTING then {
    if !tier.retire () then return std.vault.Full
    if retirement.pending then {
      retirement = Retirement { }
      commit retirement
    }
    kept.version = VERSION
    commit kept
  }
  std.vault.Ok
}

-- Commit the new instance under the device that authorized the reset
-- before starting physical deletion. Only that device can resume it.
fn fresh -> std.vault.Status = {
  if !hasdevice then return std.vault.Locked
  if state == Open && kept.version == RESETTING then return ready ()
  kept = Kept { version = RESETTING }
  assert randombytes instance[0..32]
  wrap kept.slots[0]
  commit kept
  opened ()
  if kept.version == RESETTING then std.vault.Full else std.vault.Ok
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
  if kept.version != VERSION && kept.version != MEMBERSHIP_VERSION && kept.version != ACCOUNT_VERSION && kept.version != RESETTING then return
  for i in 0..SLOTS {
    if kept.slots[i].kind == DEVICE && unwrap kept.slots[i] then {
      opened ()
      return
    }
  }
}

-- The account's compartment gains a key item kept to derive.
fn deposit name str, secret str -> std.vault.Status = {
  use std.vault std.account
  let available = ready ()
  if available != vault.Ok then return available
  let dual = secret.len == account.DUAL_BYTES
  if dual then {
    if !account.dualkey secret || !same name (account.keyname 1) && !same name (account.keyname 2) then return vault.Invalid
  } else if secret.len < vault.SECRET_MIN || secret.len > vault.SECRET_MAX then return vault.Invalid
  for i in 0..CLIENTS {
    if compartments[i].live && compartments[i].account then {
      if retirement.pending then {
        var issuer = Compartment { account = true, label = retirement.label }
        enter issuer
        if !completeout issuer then return vault.Full
      }
      return storelocal compartments[i] name (if dual then DUAL_ACCOUNT else DEPOSITED) (purposeof vault.Derives) secret false
    }
  }
  vault.Invalid
}

fn govern q ref std.vault.Request -> std.vault.Reply = {
  var reply = std.vault.Reply { serial = q.serial, status = std.vault.Invalid }
  if q.op == std.vault.Reset then reply.status = fresh () else if q.op == std.vault.Deposit then reply.status = deposit q.name q.data
  reply
}

-- Persist the sign-out request before retiring a Space or deleting a key.
-- Recovery can finish the intent without a network or an AP session.
type Retirement = rec
  pending bool,
  keep byte,
  label buffer 231 byte,
  replacement Row

persist retirement Retirement

fn clearrow c ref Compartment, name str = {
  let place = find c (nametag c name)
  if place >= 0 then kept.rows[place] = Row { }
}

fn completeout c ref Compartment -> bool = {
  if !tier.retire () then return false
  let tag = nametag c "identity"
  var place = find c tag
  if retirement.replacement.used then {
    if place < 0 && retirement.keep == 0 then {
      for i in 0..ROWS {
        if !kept.rows[i].used then {
          place = i
          break
        }
      }
    }
    if place < 0 then return false
    kept.rows[place] = retirement.replacement
  } else clearrow c "identity"
  for i in 1..std.account.KEYSLOTS + 1 {
    let slot = byte i
    if (!retirement.replacement.used || retirement.keep != 0) && slot != retirement.keep then {
      clearrow c (std.account.keyname slot)
      clearrow c (std.account.signername slot)
    }
  }
  commit kept
  if retirement.replacement.used then {
    var saved = buffer std.vault.VALUE_MAX byte
    if read c "identity" DATA 0 saved != std.vault.Ok || saved.len < 20 then return false
    tier.locator = tier.Locator { phase = tier.CREATING, logical = std.account.storeid saved[2..18], label = c.label }
    commit tier.locator
  }
  retirement = Retirement { }
  commit retirement
  true
}

fn signout c ref Compartment -> std.vault.Status = {
  if !retirement.pending then {
    retirement = Retirement { pending = true, label = c.label }
    commit retirement
  }
  if completeout c then std.vault.Ok else std.vault.Full
}

-- Only the AP compartment can publish a verified identity. A legacy
-- locally sealed key still signs for AP. Until deposited under the new
-- authenticated kind its provenance is unknown and its tier stays closed.
fn confirm c ref Compartment, q ref std.vault.Request -> std.vault.Status = {
  use std.vault
  if q.data.len < 20 || q.data[0] != 1 then return vault.Invalid
  let slot = q.data[1]
  if slot != 1 && slot != 2 || !same q.name (std.account.keyname slot) then return vault.Invalid
  let place = find c (nametag c q.name)
  if place >= 0 && kept.rows[place].kind == DUAL_ACCOUNT then {
    var encoded = buffer vault.VALUE_MAX byte
    let matches = readrow c kept.rows[place] encoded == vault.Ok && std.account.dualkey encoded && same encoded[4..20] q.data[2..18]
    erasebytes encoded[0..encoded.len]
    if !matches then return vault.Invalid
  }
  let display = int q.data[18]
  if display > 254 || q.data.len < 20 + display || int q.data[19 + display] + 20 + display != q.data.len then return vault.Invalid
  var secret = buffer vault.VALUE_MAX byte
  let found = read c q.name DEPOSITED (purposeof vault.Derives) secret
  if found != vault.Ok then return found
  if secret.len != 16 then return vault.Invalid
  var old = buffer vault.VALUE_MAX byte
  let status = read c "identity" DATA 0 old
  if status != vault.Ok && status != vault.Absent && status != vault.Damaged then return status
  let replacing = status == vault.Damaged || status == vault.Ok && (old.len < 20 || !same old[2..18] q.data[2..18])
  if replacing || tier.locator.phase == 0 || status == vault.Absent then {
    var next = Row { used = true, kind = DATA, owner = c.owner, name = nametag c "identity" }
    var keep = slot
    if replacing then seal c next q.data else {
      let written = stagerow c "identity" DATA 0 q.data true
      if written != vault.Ok then return written
      next = kept.rows[find c next.name]
      if status == vault.Absent then keep = 0
    }
    retirement = Retirement { true, keep, c.label, next }
    commit retirement
    if !completeout c then return vault.Full
  } else if !same old q.data then {
    let written = storelocal c "identity" DATA 0 q.data true
    if written != vault.Ok then return written
  }
  let selected = tier.selectstore secret q.data[2..18] c.label
  if selected != vault.Ok then return selected
  tier.slot = slot
  vault.Ok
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
    if state == Open then return if same body device[0..32] then ready () else vault.Locked
    unlock body
    return ready ()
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

-- Keep both wire records off the long-lived client's coroutine frame.
fn answer c ref Compartment, packet str -> arr byte = {
  use std.vault
  if let decoded = decode vault.FsRequest packet then {
    var q = decoded
    var reply = vault.FsReply { serial = q.serial }
    reply.status = membership.serve c q reply
    return encode reply
  }
  if let decoded = decode vault.Request packet then {
    var q = decoded
    if q.op == vault.SignAccount then {
      var reply = vault.AccountReply { serial = q.serial }
      reply.status = accountproof.prove c q reply
      return encode reply
    }
    return encode (serve c q)
  }
  encode vault.Reply { status = vault.Invalid }
}

fn client slot int, generation u64, inbox rchan arr byte, out wchan arr byte, opening rchan bool -> int = {
  let _ = recv opening
  for packet in inbox {
    if compartments[slot].generation != generation then return 0
    if !send out (answer compartments[slot] packet) then break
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
const GRANT_SELECTION int = 7
const GRANT_NOTIFY int = 8
const GRANT_OPEN int = 9
const GRANT_FILESYSTEM int = 10

type Grant = rec
  kind int,
  slot int,
  tx opt wchan arr byte,
  rx opt rchan arr byte,
  label arr 232 byte,
  fsnotice opt wchan std.vault.FsNotice

fn admit g ref Grant, opening rchan bool = {
  let account = g.kind == GRANT_ACCOUNT
  let filesystem = g.kind == GRANT_FILESYSTEM
  let slot = if filesystem then PROGRAM_SLOTS else if account then 0 else g.slot
  if !filesystem && (slot < 0 || slot >= PROGRAM_SLOTS || compartments[slot].live) then return
  var n = 0
  while n < 231 && g.label[n] != 0 { n = n + 1 }
  if n == 0 || filesystem && !same g.label[0..n] "fs" then return
  if let tx = g.tx then if let rx = g.rx then {
    let generation = compartments[slot].generation + 1
    compartments[slot] = Compartment { live = true, account = account, filesystem = filesystem, generation = generation }
    for i in 0..n { push compartments[slot].label g.label[i] }
    if state == Open then {
      enter compartments[slot]
      tier.budgets ()
    }
    if filesystem then tier.ports.fsnotice = g.fsnotice
    compartments[slot].reader = Some (go client slot generation rx tx opening)
  }
}

-- Init retires the inactive label before its heap and store can be reused.
-- The AP compartment uses a different key derivation even if a boot changes roles.
fn erase g ref Grant -> int = {
  if ready () != std.vault.Ok then return -7
  var c = Compartment { }
  for b in g.label {
    if b == 0 then break
    push c.label b
  }
  if c.label.len == 0 then return -1
  for i in 0..PROGRAM_SLOTS {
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
  if dirty then {
    commit kept
    tier.budgets ()
  }
  0
}

-- Every grant after the first: a client's compartment, or Home's control
-- Channel, which a new Home replaces.
fn grants boot rchan Grant, waiting rchan bool = {
  for grant in boot {
    var g = grant
    if g.kind == GRANT_ACCOUNT || g.kind == GRANT_PROGRAM || g.kind == GRANT_FILESYSTEM then admit g (clone waiting) else if g.kind == GRANT_END then {
      if g.slot >= 0 && g.slot < PROGRAM_SLOTS then {
        let generation = compartments[g.slot].generation + 1
        compartments[g.slot] = Compartment { generation = generation }
        tier.budgets ()
      }
    } else if g.kind == GRANT_OPEN then {
      if state != Open then openwake = g.tx
    } else if g.kind == GRANT_SELECTION then tier.ports.selection = g.tx else if g.kind == GRANT_NOTIFY then tier.ports.notify = g.tx else if g.kind == GRANT_ERASE then {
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
