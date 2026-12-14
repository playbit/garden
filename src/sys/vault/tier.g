-- One private KVT under the vault's default store. A locator is committed
-- before its new Space, and retirement intent before releasing either.
const CREATING byte = 1

const READY byte = 2
const RETIRING byte = 3

type Locator = rec
  phase byte,
  logical arr 16 byte,
  physical arr 16 byte,
  label buffer 231 byte

persist locator Locator

-- An unflushed child stays open for a retry in this process. A reboot
-- reopens the physical ID from the creating locator.
global creating bool

global unavailable std.vault.Status
global active bool
global slot byte
global key arr 32 byte

fn derive secret str, account str -> arr 32 byte = {
  assert secret.len == 16 && account.len == 16
  let prk = mac TIER_SALT "" secret
  var info = buffer 17 byte
  for b in account { push info b }
  push info 1
  mac prk "garden.vault.rows.v1\0" info
}

fn clear = {
  creating = false
  published = 0
  slot = 0
  active = false
  key = arr 32 byte
}

-- A busy snapshot leaves the intent durable. A retry or reboot finishes
-- the same deletion before another account can select this tree.
-- A queued notice covers every intervening change. At receipt, the
-- filesystem reads the live vault stamp before retiring any session.
fn retire -> bool = {
  clear ()
  if locator.phase == 0 then return true
  if locator.phase != RETIRING then {
    locator.phase = RETIRING
    commit locator
    wakefilesystem ports
  }
  if std.replica.retire locator.physical < 0 then return false
  locator = Locator { }
  commit locator
  true
}

-- SYS_E_FULL/BUSY and KV_E_FULL/BUSY are retryable. A missing READY
-- Space, an unreadable KVT or a mismatched logical ID is damage.
fn openerror code int -> std.vault.Status = {
  if code == -5 || code == -7 || code == -67 || code == -68 then return std.vault.Full
  std.vault.Damaged
}

fn selectstore secret str, account str, label buffer 231 byte -> std.vault.Status = {
  let id = std.account.storeid account
  let nextkey = derive secret account
  if locator.phase == RETIRING || locator.phase != 0 && !same locator.logical id then {
    if !retire () then return std.vault.Full
  }
  if active then return if same key nextkey then std.vault.Ok else std.vault.Damaged
  if locator.phase == 0 then {
    locator = Locator { phase = CREATING, logical = id, label = label }
    commit locator
  }
  var physical = locator.physical
  if !creating then {
    var opened = -1
    if !same physical (arr 16 byte) then opened = std.replica.open id physical[0..16] false
    if opened == -1 && locator.phase == CREATING then {
      opened = std.replica.open id physical[0..16] true
      if opened >= 0 then {
        locator.physical = physical
        commit locator
      }
    }
    if opened < 0 then return openerror opened
  }
  if locator.phase == CREATING then {
    creating = true
    let flushed = std.replica.flush ()
    if flushed < 0 then return openerror flushed
    creating = false
    locator.phase = READY
    commit locator
  }
  key = nextkey
  active = true
  budgets ()
  std.vault.Ok
}

-- Unlock and ordinary compartment requests both retry a saved selection.
-- Only a local account compartment is used to authenticate its credential.
fn restore -> std.vault.Status = {
  use std.vault
  if active then return vault.Ok
  if locator.phase == 0 then return vault.Absent
  if locator.phase == RETIRING then return vault.Full
  var c = Compartment { account = true, label = locator.label }
  enter c
  var identity = buffer vault.VALUE_MAX byte
  if read c "identity" DATA 0 identity != vault.Ok || identity.len < 20 || identity[0] != 1 then return vault.Damaged
  let saved = identity[1]
  if saved != 1 && saved != 2 || !same locator.logical (std.account.storeid identity[2..18]) then return vault.Damaged
  var secret = buffer vault.VALUE_MAX byte
  if read c (std.account.keyname saved) DEPOSITED (purposeof vault.Derives) secret != vault.Ok || secret.len != 16 then return vault.Damaged
  let status = selectstore secret identity[2..18] c.label
  if status == vault.Ok then slot = saved
  status
}

-- A secret compartment key and two opaque indexes. Only these indexes,
-- the row header and the authenticated ciphertext can reach KVR.
fn compartment label str -> Compartment = {
  var c = Compartment { }
  c.key = mac key "garden.vault.program.v1\0" label
  let tag = mac c.key "garden.vault.owner.v1\0" ""
  for i in 0..16 { c.owner[i] = tag[i] }
  c
}

const HEADER int = 34
const OVERHEAD int = HEADER + 16
const MAX int = std.vault.VALUE_MAX + OVERHEAD

fn index c ref Compartment, tag str -> arr 48 byte = {
  var id = arr 48 byte
  for i in 0..16 { id[i] = c.owner[i] }
  for i in 0..32 { id[16 + i] = tag[i] }
  id
}

fn fetch c ref Compartment, name str, row ref Row -> std.vault.Status = {
  if !active then return std.vault.Absent
  row.name = nametag c name
  var bytes = arr MAX byte
  let n = std.replica.read (index c row.name) bytes[0..MAX]
  if n == -66 then return std.vault.Absent
  if n < OVERHEAD || n > MAX then return std.vault.Damaged
  row.kind = bytes[0]
  row.purpose = bytes[1]
  row.size = u32 (n - OVERHEAD)
  for i in 0..32 { row.salt[i] = bytes[2 + i] }
  for i in 0..n - HEADER { row.sealed[i] = bytes[HEADER + i] }
  std.vault.Ok
}

fn lookup local ref Compartment, name str, kind byte, purpose byte, out ref buffer std.vault.VALUE_MAX byte -> std.vault.Status = {
  use std.vault
  if !accountsync local then return vault.Absent
  if !active then return unavailable
  var c = compartment local.label
  var row = Row { }
  let found = fetch c name row
  if found != vault.Ok then return found
  if row.kind != kind || row.purpose != purpose then return vault.Absent
  var plain = arr vault.VALUE_MAX byte
  if !unseal c row plain[0..plain.len] then return vault.Damaged
  for i in 0..int row.size { push out plain[i] }
  vault.Ok
}

fn writeitem local ref Compartment, name str, kind byte, purpose byte, plain str -> std.vault.Status = {
  use std.vault
  if !accountsync local || name.len == 0 then return vault.Invalid
  if !active then return if unavailable == vault.Absent then vault.Locked else unavailable
  if find local (nametag local name) >= 0 then return vault.Exists
  var c = compartment local.label
  var row = Row { }
  let found = fetch c name row
  if found != vault.Ok && found != vault.Absent then return found
  if found == vault.Ok && (kind != DATA || row.kind != DATA) then return vault.Exists
  let count, bytes = std.replica.usage c.owner
  if count < 0 then return vault.Damaged
  var items = count
  var used = bytes - count * OVERHEAD
  for r in kept.rows {
    if r.used && same r.owner local.owner then {
      items = items + 1
      used = used + int r.size
    }
  }
  if found == vault.Ok then used = used - int row.size else items = items + 1
  if items > ITEMS || used + plain.len > BYTES then return vault.Full
  row.kind = kind
  row.purpose = purpose
  seal c row plain
  var encoded = buffer MAX byte
  push encoded kind
  push encoded purpose
  for b in row.salt { push encoded b }
  for i in 0..plain.len + 16 { push encoded row.sealed[i] }
  if std.replica.write (index c row.name) encoded < 0 then return vault.Full
  vault.Ok
}

fn remove local ref Compartment, name str -> std.vault.Status = {
  if !accountsync local then return std.vault.Absent
  if !active then return unavailable
  var c = compartment local.label
  var row = Row { }
  let found = fetch c name row
  if found != std.vault.Ok then return found
  if std.replica.write (index c row.name) "" < 0 then return std.vault.Full
  std.vault.Ok
}

type Ports = rec selection opt wchan arr byte, notify opt wchan arr byte, fsnotice opt wchan std.vault.FsNotice

global ports Ports
global published u64

fn wakefilesystem h ref Ports = {
  if let tx = h.fsnotice then {
    select {
      send tx std.vault.FsNotice { } _ => { }
      default => { }
    }
    h.fsnotice = Some tx
  }
}

-- Every message on this port names the currently published selection.
fn announce h ref Ports -> std.vault.Status = {
  if let tx = h.notify then {
    let ok = sendraw tx (encode std.account.Selection { published, locator.logical }) None
    h.notify = Some tx
    return if ok then std.vault.Ok else std.vault.Full
  }
  std.vault.Closed
}

fn publish h ref Ports, c ref Compartment, q ref std.vault.Request -> std.vault.Status = {
  use std.vault
  if q.info.len != 8 || q.data.len < 20 then return vault.Invalid
  var stored = buffer vault.VALUE_MAX byte
  if read c "identity" DATA 0 stored != vault.Ok || !same stored q.data then return vault.Absent
  let status = confirm c q
  if status != vault.Ok then return status
  let generation = load u64 q.info 0
  if generation == 0 then return vault.Invalid
  if let tx = h.selection then {
    var port = tx
    var result = 0
    if published != generation then result = std.replica.publish port generation locator.logical
    h.selection = Some port
    if result < 0 then return vault.Full
    published = generation
    return announce h
  }
  vault.Ok
}

-- Local-only rows have secret owner tags. While an older compartment has no
-- live grant we cannot recover its label. Reserve the largest such local
-- balance for an unknown incoming prefix until its program next opens.
-- A local budget change has no KVT revision. Wake the existing KVR pair
-- when a previously refused import gains capacity.
fn budgets = {
  if !active then return
  var limits = arr 120 byte
  var count = 1
  var unknownitems = 0
  var unknownbytes = 0
  for slot in 0..CLIENTS {
    let c = ref compartments[slot]
    if !c.live || !accountsync c then continue
    var remote = compartment c.label
    let items, bytes = localusage c.owner
    let pos = count * 24
    for i in 0..16 { limits[pos + i] = remote.owner[i] }
    store limits (pos + 16) (u32 (ITEMS - items))
    store limits (pos + 20) (u32 (BYTES - bytes))
    count = count + 1
  }
  for r in kept.rows {
    if !r.used then continue
    var known = false
    for slot in 0..CLIENTS {
      if compartments[slot].live && same compartments[slot].owner r.owner then known = true
    }
    if known then continue
    let items, bytes = localusage r.owner
    if items > unknownitems then unknownitems = items
    if bytes > unknownbytes then unknownbytes = bytes
  }
  store limits 16 (u32 (ITEMS - unknownitems))
  store limits 20 (u32 (BYTES - unknownbytes))
  let retry = std.replica.limits limits[0..count * 24]
  assert retry >= 0
  if retry != 0 && published != 0 then wakepair ports
}

fn wakepair h ref Ports = {
  if let tx = h.selection then {
    var msg = arr 16 byte
    store msg 0 (u32 4)
    store msg 8 published
    let _ = sendraw tx msg None
    h.selection = Some tx
  }
}

fn localusage owner str -> int, int = {
  var items = 0
  var bytes = 0
  for r in kept.rows {
    if r.used && same r.owner owner then {
      items = items + 1
      bytes = bytes + int r.size
    }
  }
  items, bytes
}
