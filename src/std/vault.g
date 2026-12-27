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
type Op = enum#u32 Put#1 | Get#2 | Keep#3 | Sign#4 | Derive#5 | Expand#6 | Forget#7 | Deposit#8 | Reset#9 | PutAccount#10 | KeepAccount#11 | Confirm#12 | SignOut#13 | SelectAccount#14 | ForgetUnused#15 | SignAccount#16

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

type AccountReply = rec
  serial u32,
  status Status,
  account arr 16 byte,
  data buffer 3374 byte

fn proofreply encoded str, out ref ap.AccountProof -> bool = {
  if let reply = decode AccountReply encoded then {
    let zero = arr 16 byte
    if reply.status == Ok && (reply.data.len == 64 && ap.equal reply.account zero || reply.data.len == 3374 && reply.data[0] == 1 && !ap.equal reply.account zero) then {
      out.account = reply.account
      ap.proofframe reply.data out.frame
      return true
    }
  }
  false
}

fn submitproof v ref Link, slot byte, name str, email str, nonce str -> u32 = {
  if slot < 1 || slot > 2 || name.len > 253 || email.len < 1 || email.len > 254 || nonce.len != 32 then return 0
  var body = arr 286 byte
  blit body[0..email.len] email
  blit body[email.len..email.len + 32] nonce
  submit v SignAccount Plain (account.keyname slot) "" body[0..32 + email.len] name
}

fn accountproof v ref Link, slot byte, name str, email str, nonce str, out ref ap.AccountProof -> bool = proofreply (correlated v (submitproof v slot name email nonce) true) out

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
-- stay out of the frame of every coroutine that calls them.
fn packet op Op, purpose Use, name str, to str, data str, info str -> arr byte = {
  if !fits name to data info then return copy ""
  var r = Request { serial = nextserial (), op = op, purpose = purpose }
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
      blit bytes r.data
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
      blit bytes r.data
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

fn nextserial -> u32 = {
  serial = if serial == 0xffffffff then 1 else serial + 1
  serial
}

fn link out wchan arr byte, inbox rchan arr byte -> Link = {
  let give, take = channel bool 1
  try send give true
  Link { out, inbox, give, take }
}

-- The compartment init granted this program. For a graphical start,
-- std.start also holds the scene ends for std.ui.windowon.
fn open grants ref start.Grants -> opt Link = {
  if let tx = grants.vaultout then if let rx = grants.vaultin then return Some (link tx rx)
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
-- A predecessor vault uses serial zero for an unknown extended request.
fn correlated v ref Link, id u32, extended bool -> arr byte = {
  if id == 0 then return copy ""
  for reply in v.inbox {
    if reply.len >= 4 then {
      let got = load u32 reply 0
      if got == id then {
        let _ = send v.give true
        return reply
      }
      if extended && got == 0 then if let legacy = decode Reply reply then {
        if legacy.status == Invalid then {
          let _ = send v.give true
          return reply
        }
      }
    }
  }
  let _ = send v.give true
  copy ""
}

fn collect v ref Link, id u32 -> arr byte = correlated v id false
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

-- Device-local filesystem keys. Roles distinguish policy authority, edit
-- authority, recipient decryption and symmetric epoch secrets at rest.
type FsRole = enum#u32 OwnerKey#0 | WriterKey#1 | RecipientKey#2 | EpochKey#3

type FsUse = enum#byte PolicyKey#1 | GroupKey#2 | DescriptorKey#3 | PayloadKey#4
type FsOp = enum#u32 GenerateFs#10 | PublicFs#11 | SignFs#12 | WrapFs#13 | ImportFs#14 | WorkingFs#15 | AccountFs#16 | AttestFs#17 | OpenChallengeFs#18 | StampFs#19

-- A membership call carries at most one 1,216-byte public key or one
-- 1,169-byte wrap. Its largest reply carries one ML-DSA-65 signature.
type FsRequest = rec
  serial u32,
  op FsOp,
  role FsRole,
  name buffer NAME_MAX byte,
  to buffer NAME_MAX byte,
  context fs_wrap.Context,
  commitment arr 32 byte,
  data buffer 1216 byte

type FsReply = rec serial u32, status Status, data buffer 3309 byte
type FsAccount = rec id arr 16 byte, verifier arr 32 byte

-- Init sends the compartment ends first. Later empty notices wake the
-- filesystem when the vault retires an account selection.
type FsNotice = rec out opt wchan arr byte, inbox opt rchan arr byte

type FsStamp = rec selection arr 32 byte, revision arr 32 byte
type FsProof = enum#byte Invitation#1 | Device#2 | Possession#3 | Offer#4

-- The account key attests a filesystem statement under a distinct purpose.
fn fsproof purpose FsProof, id str, digest str -> arr 32 byte = {
  assert id.len == 16 && digest.len == 32
  var message = buffer 80 byte
  for b in "garden.fs.account.v1\0" { push message b }
  push message (byte purpose)
  for b in id { push message b }
  for b in digest { push message b }
  sha256 message
}

-- ML-DSA pure mode signs a 32-byte digest of the canonical statement.
fn fsdomain role FsRole -> str = {
  if role == OwnerKey then return "garden.fs.owner.v1"
  if role == WriterKey then return "garden.fs.writer.v1"
  ""
}

fn fspacket id u32, op FsOp, role FsRole, name str, to str, context ref fs_wrap.Context, data str, commitment str -> arr byte = {
  var q = FsRequest { serial = id, op = op, role = role, context = copy context }
  for b in name { push q.name b }
  for b in to { push q.to b }
  for b in data { push q.data b }
  blit q.commitment[0..commitment.len] commitment
  encode q
}

fn fssubmit v ref Link, op FsOp, role FsRole, name str, to str, context ref fs_wrap.Context, data str, commitment str -> u32 = {
  if let _ = recv v.take then {
    let id = nextserial ()
    let bytes = fspacket id op role name to context data commitment
    if send v.out bytes then return id
    let _ = send v.give true
  }
  0
}

fn fsreply bytes str -> Status, arr byte = {
  if let r = decode FsReply bytes then return r.status, copy r.data[0..r.data.len]
  if let legacy = decode Reply bytes then {
    if legacy.serial == 0 && legacy.status == Invalid then return Invalid, copy ""
  }
  Closed, copy ""
}

-- These readers do not suspend, so the record and the stack it is copied
-- through are gone before a caller waits again.
fn fsstatus bytes str -> Status = {
  let status, _ = fsreply bytes
  status
}

-- A reply that must fill out exactly.
fn fsvalue bytes str, out view byte -> Status = {
  let status, data = fsreply bytes
  if status != Ok then return status
  if data.len != out.len then return Damaged
  blit out data
  Ok
}

-- The encoded reply, or none when the vault is gone.
fn fscall v ref Link, op FsOp, role FsRole, name str, to str, context ref fs_wrap.Context, data str, commitment str -> arr byte = {
  if name.len == 0 != (op == AccountFs || op == AttestFs) || name.len > NAME_MAX || to.len > NAME_MAX || data.len > 1216 then return encode FsReply { status = Invalid }
  if op == ImportFs && commitment.len != 32 || op != ImportFs && commitment.len != 0 then return encode FsReply { status = Invalid }
  let id = fssubmit v op role name to context data commitment
  correlated v id true
}

-- Only the dedicated filesystem channel may ask about the confirmed account.
fn fsaccount v ref Link -> Status, FsAccount = {
  var context = fs_wrap.Context { }
  var bytes = arr 48 byte
  let status = fsvalue (fscall v AccountFs OwnerKey "" "" context "" "") bytes
  if status != Ok then return status, FsAccount { }
  if let account = decode FsAccount bytes then return Ok, account
  Damaged, FsAccount { }
}

-- A change to the selected account or either device key changes the stamp.
-- The filesystem obtains the account and device from the verified keys first.
fn fsstamp v ref Link, account arr 16 byte, writer str, recipient str -> Status, FsStamp = {
  var context = fs_wrap.Context { }
  var bytes = arr 64 byte
  let status = fsvalue (fscall v StampFs WriterKey writer recipient context account "") bytes
  if status != Ok then return status, FsStamp { }
  if let stamp = decode FsStamp bytes then return Ok, stamp
  Damaged, FsStamp { }
}

fn fsattest v ref Link, expected FsAccount, purpose FsProof, digest arr 32 byte -> Status, arr 64 byte = {
  var context = fs_wrap.Context { }
  var data = arr 81 byte
  store data 0 expected
  data[48] = byte purpose
  store data 49 digest
  var signature = arr 64 byte
  let status = fsvalue (fscall v AttestFs OwnerKey "" "" context data "") signature
  status, signature
}

fn fsgenerate v ref Link, name str, role FsRole -> Status = {
  var context = fs_wrap.Context { }
  fsstatus (fscall v GenerateFs role name "" context "" "")
}

-- The encoded public key, or the commitment for an epoch secret.
fn fspublic v ref Link, name str, role FsRole -> Status, arr byte = {
  var context = fs_wrap.Context { }
  fsreply (fscall v PublicFs role name "" context "" "")
}

fn fssign v ref Link, name str, role FsRole, digest str -> Status, arr byte = {
  var context = fs_wrap.Context { }
  fsreply (fscall v SignFs role name "" context digest "")
}

fn fsenvelope v ref Link, epochname str, recipientkey str, context ref fs_wrap.Context -> Status, arr byte = fsreply (fscall v WrapFs EpochKey epochname "" context recipientkey "")

-- Verify the signed epoch commitment before publishing the recovered secret.
fn fsimport v ref Link, recipientname str, epochname str, context ref fs_wrap.Context, wrapped str, commitment str -> Status = fsstatus (fscall v ImportFs RecipientKey recipientname epochname context wrapped commitment)

fn fsworking v ref Link, epochname str, usage FsUse -> Status, arr 32 byte = {
  var context = fs_wrap.Context { }
  var input = arr 1 byte
  input[0] = byte usage
  var key = arr 32 byte
  let status = fsvalue (fscall v WorkingFs EpochKey epochname "" context input "") key
  status, key
}

-- Only an enrollment nonce can cross this boundary. The HPKE context
-- distinguishes these messages from envelopes carrying an epoch secret.
fn fschallenge v ref Link, name str, context ref fs_wrap.Context, wrapped str -> Status, arr 32 byte = {
  var nonce = arr 32 byte
  let status = fsvalue (fscall v OpenChallengeFs RecipientKey name "" context wrapped "") nonce
  status, nonce
}
