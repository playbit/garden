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

fn request op Op, name str, data str -> opt Request = {
  if name.len > NAME_MAX || data.len > VALUE_MAX then return None
  var r = Request { op = op }
  for b in name { push r.name b }
  for b in data { push r.data b }
  Some r
}

fn deposit name str, secret str -> opt Request = request Deposit name secret
fn reset -> Request = Request { op = Reset }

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

-- A canceled caller gives the token back before its reply arrives. The
-- next caller meets that reply first and passes it by its serial.
fn call v ref Link, request ref Request -> Reply = {
  var answer = Reply { status = Closed }
  if let _ = recv v.take then {
    serial = serial + 1
    if serial == 0 then serial = 1
    let id = serial
    request.serial = id
    if send v.out (encode (copy request)) then {
      loop {
        if let packet = recv v.inbox then {
          if let reply = decode Reply packet then {
            if reply.serial == id then {
              answer = reply
              break
            }
          }
        } else break
      }
    }
    let _ = send v.give true
  }
  answer
}

fn ask v ref Link, op Op, name str, data str -> Reply = {
  if let made = request op name data then {
    var r = made
    return call v r
  }
  Reply { status = Invalid }
}

fn put v ref Link, name str, value str -> Status = (ask v Put name value).status
fn get v ref Link, name str -> Reply = ask v Get name ""
fn sign v ref Link, name str, message str -> Reply = ask v Sign name message
fn derive v ref Link, name str, context str -> Reply = ask v Derive name context
fn forget v ref Link, name str -> Status = (ask v Forget name "").status

fn keep v ref Link, name str, secret str, purpose Use -> Status = {
  if let made = request Keep name secret then {
    var r = made
    r.purpose = purpose
    return (call v r).status
  }
  Invalid
}

-- HKDF-SHA256 (RFC 5869) of the key item source, kept to derive, as a new
-- key item to.
fn expand v ref Link, source str, salt str, info str, to str, purpose Use -> Status = {
  if to.len > NAME_MAX || info.len > INFO_MAX then return Invalid
  if let made = request Expand source salt then {
    var r = made
    r.purpose = purpose
    for b in to { push r.to b }
    for b in info { push r.info b }
    return (call v r).status
  }
  Invalid
}
