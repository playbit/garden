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
type Op = enum u32 Put#1 | Get#2 | Keep#3 | Sign#4 | Derive#5 | Expand#6 | Forget#7 | Deposit#8 | Reset#9

-- What a key item does, fixed when it is kept. A data item has no use.
type Use = enum u32 Plain#0 | Signs#1 | Derives#2

-- Absent answers a read of a name with no item of the kind and use the
-- operation needs. Exists refuses a store onto a name another item holds.
-- Damaged is an item whose stored row no longer opens. Closed is the
-- client's own: the vault's Channel is gone.
type Status = enum u32 Ok#0 | Absent#1 | Locked#2 | Exists#3 | Full#4 | Invalid#5 | Damaged#6 | Closed#7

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

-- A request's bytes, or none when a part is longer than its limit. This
-- and the readers below do not suspend, so their records stay out of a
-- coroutine's frame: a caller carries bytes on its data stacks instead.
fn packet op Op, purpose Use, name str, to str, data str, info str -> arr byte = {
  if name.len > NAME_MAX || to.len > NAME_MAX || data.len > VALUE_MAX || info.len > INFO_MAX then return copy ""
  var r = Request { op = op, purpose = purpose }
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

-- What a reply carries: a value, a signature or derived bytes. None
-- unless the status is Ok.
fn value reply str -> arr byte = {
  if let r = decode Reply reply then { if r.status == Ok then return copy r.data[0..r.data.len] }
  copy ""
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

fn share v ref Link -> Link = Link { clone v.out, clone v.inbox, clone v.give, clone v.take }

-- The reply to a request's bytes, or none. A canceled caller gives the
-- token back before its reply arrives. The next caller meets that reply
-- first and passes it by its serial.
fn call v ref Link, request arr byte -> arr byte = {
  var p = request
  var answer = copy ""
  if p.len < 4 then return answer
  if let _ = recv v.take then {
    serial = serial + 1
    if serial == 0 then serial = 1
    let id = serial
    store p 0 id
    if send v.out p then {
      loop {
        if let reply = recv v.inbox then {
          if reply.len >= 4 && load u32 reply 0 == id then {
            answer = reply
            break
          }
        } else break
      }
    }
    let _ = send v.give true
  }
  answer
}

-- A request with a part too long is Invalid here, before the vault hears of it.
fn outcome v ref Link, request arr byte -> Status = if request.len == 0 then Invalid else status (call v request)

fn put v ref Link, name str, data str -> Status = outcome v (packet Put Plain name "" data "")
fn forget v ref Link, name str -> Status = outcome v (packet Forget Plain name "" "" "")
fn keep v ref Link, name str, secret str, purpose Use -> Status = outcome v (packet Keep purpose name "" secret "")

fn get v ref Link, name str -> Status, arr byte = {
  let request = packet Get Plain name "" "" ""
  if request.len == 0 then return Invalid, copy ""
  let reply = call v request
  status reply, value reply
}

-- A 64-byte Ed25519 signature by the key item, or none.
fn sign v ref Link, name str, message str -> arr byte = value (call v (packet Sign Plain name "" message ""))

-- HMAC-SHA256 of the context under the key item, 32 bytes, or none.
fn derive v ref Link, name str, context str -> arr byte = value (call v (packet Derive Plain name "" context ""))

-- HKDF-SHA256 (RFC 5869) of the key item source, kept to derive, as a new
-- key item to.
fn expand v ref Link, source str, salt str, info str, to str, purpose Use -> Status = outcome v (packet Expand purpose source to salt info)
