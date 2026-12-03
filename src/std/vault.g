-- The vault's protocol and its client (docs/vault.md). A request acts on
-- the compartment of the Channel it arrives on, so it names no cell. Both
-- records cross as their encoded bytes, one reply for each request.

-- The longest item name, in bytes.
const NAME_MAX int = 64

-- The longest data value, message to sign, derive context and expand salt.
const VALUE_MAX int = 1024

-- The longest HKDF info of an expand.
const INFO_MAX int = 256

-- A key item's secret is 16 to 64 bytes. One kept to sign is 32, an
-- Ed25519 seed (RFC 8032 section 5.1.5).
const SECRET_MIN int = 16

const SECRET_MAX int = 64
const SEED int = 32

-- Deposit and Reset are Home's, on its control Channel. The rest are a
-- client's, on its compartment Channel.
type Op = enum#u32 Put#1 | Get#2 | Keep#3 | Sign#4 | Derive#5 | Expand#6 | Forget#7 | Deposit#8 | Reset#9 | PutAccount#10 | KeepAccount#11 | Confirm#12 | SignOut#13 | SelectAccount#14 | ForgetUnused#15

-- What a key item does, fixed when it is kept. A data item has no use.
type Use = enum#u32 Plain#0 | Signs#1 | Derives#2

-- Absent answers a read of a name with no item of the kind and use the
-- operation needs. Exists refuses a store onto a name another item holds.
-- Damaged is an item whose stored row no longer opens. Closed is the
-- client's own: the vault's Channel is gone.
type Status = enum#u32 Ok#0 | Absent#1 | Locked#2 | Exists#3 | Full#4 | Invalid#5 | Damaged#6 | Closed#7

-- data is a put's value, a keep's or deposit's secret, a sign's message,
-- a derive's context or an expand's salt. to and info are an expand's.
type Request = rec
  serial u32,
  op Op,
  purpose Use,
  name buffer NAME_MAX byte,
  to buffer NAME_MAX byte,
  data buffer VALUE_MAX byte,
  info buffer INFO_MAX byte

-- data is a get's value, a sign's 64-byte signature or a derive's 32 bytes.
type Reply = rec serial u32, status Status, data buffer VALUE_MAX byte

-- A request's record, for a caller that serves or encodes it itself.
fn request op Op, name str, data str -> opt Request = {
  if name.len > NAME_MAX || data.len > VALUE_MAX then return None
  var r = Request { op = op }
  for b in name { push r.name b }
  for b in data { push r.data b }
  Some r
}

-- Whether a request's parts are within their limits.
fn fits name str, to str, data str, info str -> bool = name.len <= NAME_MAX && to.len <= NAME_MAX && data.len <= VALUE_MAX && info.len <= INFO_MAX

-- A request's bytes with a serial of its own, or none when a part does
-- not fit. This and the readers below do not suspend, so their records
-- stay out of a coroutine's frame, which is static data 128 times over.
fn packet op Op, purpose Use, name str, to str, data str, info str -> arr byte = {
  if !fits name to data info then return copy ""
  serial = serial + 1
  if serial == 0 then serial = 1
  var r = Request { serial = serial, op = op, purpose = purpose }
  for b in name { push r.name b }
  for b in to { push r.to b }
  for b in data { push r.data b }
  for b in info { push r.info b }
  encode r
}

fn deposit name str, secret str -> arr byte = packet Deposit Plain name "" secret ""
fn reset -> arr byte = packet Reset Plain "" "" "" ""

-- A reply's status. No reply at all is the vault's Channel gone.
fn status reply str -> Status = {
  if let r = decode Reply reply then return r.status
  Closed
}

-- Mark an item for the confirmed account. Unmarked put and keep stay local.
fn putaccount v ref Link, name str, data str -> Status = if fits name "" data "" then outcome v (submit v PutAccount Plain name "" data "") else Invalid

fn keepaccount v ref Link, name str, secret str, purpose Use -> Status = if fits name "" secret "" then outcome v (submit v KeepAccount purpose name "" secret "") else Invalid

-- A data item's value from a reply. None unless the status is Ok.
fn value reply str -> arr byte = {
  if let r = decode Reply reply then { if r.status == Ok then return copy r.data[0..r.data.len] }
  copy ""
}

-- A reply's 64 bytes, and whether it held them.
fn signature reply str -> bool, arr 64 byte = {
  var bytes = arr 64 byte
  if let r = decode Reply reply then {
    if r.status == Ok && r.data.len == 64 then {
      for i in 0..64 { bytes[i] = r.data[i] }
      return true, bytes
    }
  }
  false, bytes
}

-- A reply's 32 bytes, and whether it held them.
fn derived reply str -> bool, arr 32 byte = {
  var bytes = arr 32 byte
  if let r = decode Reply reply then {
    if r.status == Ok && r.data.len == 32 then {
      for i in 0..32 { bytes[i] = r.data[i] }
      return true, bytes
    }
  }
  false, bytes
}

-- A cell's ends of its compartment Channel. The token admits one request
-- at a time, since every coroutine of the cell shares the one Channel.
type Link = rec
  out wchan arr byte,
  inbox rchan arr byte,
  give wchan bool,
  take rchan bool

global serial u32 = 0

fn link out wchan arr byte, inbox rchan arr byte -> Link = {
  let give, take = channel bool 1
  try send give true
  Link { out, inbox, give, take }
}

-- The compartment init granted this program. For a graphical start,
-- std.start also holds the scene ends for std.ui.windowon.
fn open -> opt Link = {
  start.read ()
  let grants = ref start.grants
  if let port = grants.compartment then return Some (link (clone port.out) (clone port.inbox))
  None
}

fn share v ref Link -> Link = Link { clone v.out, clone v.inbox, clone v.give, clone v.take }

-- A request out under the token, and its serial, or 0 with the token
-- given back. A cell has 64 data stacks and a coroutine holds its deepest
-- chain's for life, so the request's bytes stay in here: they are gone
-- from the caller's stacks before the reply needs one.
fn submit v ref Link, op Op, purpose Use, name str, to str, data str, info str -> u32 = {
  if !fits name to data info then return 0
  if let _ = recv v.take then {
    let request = packet op purpose name to data info
    let id = load u32 request 0
    if send v.out request then return id
    let _ = send v.give true
  }
  0
}

-- The reply to the request of that serial, or none, and the token given
-- back. A canceled caller gives the token back before its reply arrives.
-- The next caller meets that reply first and passes it by its serial.
fn collect v ref Link, id u32 -> arr byte = {
  if id == 0 then return copy ""
  for reply in v.inbox {
    if reply.len >= 4 && load u32 reply 0 == id then {
      let _ = send v.give true
      return reply
    }
  }
  let _ = send v.give true
  copy ""
}

fn outcome v ref Link, id u32 -> Status = status (collect v id)

-- A request with a part too long is Invalid here, before the vault hears of it.
fn put v ref Link, name str, data str -> Status = if fits name "" data "" then outcome v (submit v Put Plain name "" data "") else Invalid

fn forget v ref Link, name str -> Status = if fits name "" "" "" then outcome v (submit v Forget Plain name "" "" "") else Invalid
fn keep v ref Link, name str, secret str, purpose Use -> Status = if fits name "" secret "" then outcome v (submit v Keep purpose name "" secret "") else Invalid

-- A data item's value, or none with the status that says why.
fn get v ref Link, name str -> Status, arr byte = {
  if !fits name "" "" "" then return Invalid, copy ""
  let reply = collect v (submit v Get Plain name "" "" "")
  status reply, value reply
}

-- An Ed25519 signature by the key item, and whether the vault made one.
fn sign v ref Link, name str, message str -> bool, arr 64 byte = signature (collect v (submit v Sign Plain name "" message ""))

-- HMAC-SHA256 of the context under the key item, and whether the vault
-- made one.
fn derive v ref Link, name str, context str -> bool, arr 32 byte = derived (collect v (submit v Derive Plain name "" context ""))

-- HKDF-SHA256 (RFC 5869) of the key item source, kept to derive, as a new
-- key item to.
fn expand v ref Link, source str, salt str, info str, to str, purpose Use -> Status = if fits source to salt info then outcome v (submit v Expand purpose source to salt info) else Invalid
