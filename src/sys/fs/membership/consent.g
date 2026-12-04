-- The public Playbit account issuer. Development images can pin their own
-- authority when built. An invitation never carries a selectable issuer.
const ISSUER str = "2ef638697b0611e113fd2297f57c41ecf3ac50fb14ae5bb3bfe246ab5427c636"

fn issuer -> arr 32 byte = {
  var key = arr 32 byte
  for i in 0..32 {
    key[i] = std.quic.x509.digit ISSUER[2 * i] << 4 | std.quic.x509.digit ISSUER[2 * i + 1]
  }
  key
}

type Accounts = rec owner std.vault.FsAccount, recipient std.vault.FsAccount
type Outstanding = rec digest std.fs.Digest, head std.fs.Digest, recipient arr 16 byte

-- Issue only from the mounted owner's live policy. The local operation keeps
-- its own digest. A different offer for the same recipient cannot satisfy it.
fn issue keeper ref std.vault.Link, owner str, target arr 16 byte, request ref Outstanding, packet ref buffer byte -> std.vault.Status = {
  use std.vault
  if !blobs.same request.digest (arr 32 byte) || !journal.current.pinned || journal.current.forked || journal.current.count < 1 then return vault.Invalid
  if blobs.same target (arr 16 byte) || blobs.same target journal.current.origin then return vault.Invalid
  let ready, account = vault.fsaccount keeper
  if ready != vault.Ok then return ready
  if !blobs.same account.id journal.current.origin then return vault.Invalid
  let head = journal.current.history[journal.current.count - 1].head
  var bootstrap = buffer byte
  let made = invitelocal journal.current.fs head keeper owner bootstrap
  if made != vault.Ok then return made
  if !blobs.same bootstrap[24..40] account.id || !blobs.same bootstrap[40..1992] journal.current.owner then return vault.Invalid
  var nonce = arr 32 byte
  if !randombytes nonce || blobs.same nonce (arr 32 byte) then return vault.Invalid
  var offer = buffer byte
  append offer "GRDNOFR1"
  append offer account.id
  append offer target
  append offer (sha256 bootstrap)
  append offer nonce
  let signed, sig = vault.fsattest keeper account vault.Offer (sha256 offer)
  if signed != vault.Ok then return signed
  append offer sig
  request = Outstanding { sha256 offer, head, target }
  append bootstrap offer
  packet = bootstrap
  vault.Ok
}

-- Validate the entire packet before returning either verifier. The caller
-- supplies the two expected IDs from its own invitation/acceptance operation.
fn accounts key str, owner str, recipient str, packet str, receipt str -> opt Accounts = {
  use std.quic.ed25519 std.vault
  if key.len != 32 || owner.len != 16 || recipient.len != 16 || packet.len != 2256 || receipt.len != 168 then return None
  if blobs.same owner recipient || blobs.same owner (arr 16 byte) || blobs.same recipient (arr 16 byte) then return None
  let boot = packet[0..2088]
  let offer = packet[2088..2256]
  if !blobs.same boot[0..8] "GRDNINV1" || !blobs.same offer[0..8] "GRDNOFR1" || !blobs.same receipt[0..8] "GRDNCNS1" then return None
  if !blobs.same boot[24..40] owner || !blobs.same offer[8..24] owner || !blobs.same offer[24..40] recipient || blobs.same offer[72..104] (arr 32 byte) then return None
  if !blobs.same offer[40..72] (sha256 boot) || !blobs.same receipt[8..40] (sha256 offer) then return None
  if !ed25519.verify key receipt[0..104] receipt[104..168] then return None
  let a = vault.FsAccount { try decode arr 16 byte owner, try decode arr 32 byte receipt[40..72] }
  let b = vault.FsAccount { try decode arr 16 byte recipient, try decode arr 32 byte receipt[72..104] }
  if !ed25519.verify a.verifier (vault.fsproof vault.Offer a.id (sha256 offer[0..104])) offer[104..168] then return None
  if !ed25519.verify a.verifier (vault.fsproof vault.Invitation a.id (sha256 boot[0..2024])) boot[2024..2088] then return None
  Some Accounts { a, b }
}

-- The receipt supplies the recipient verifier only for the outstanding offer.
-- Transfer the operation to a one-use hybrid challenge on success.
fn beginchallenge state ref State, request ref Outstanding, packet str, receipt str, entry ref Enrollment, pending ref Pending, wrap view byte -> bool = {
  if !state.pinned || state.forked || state.count < 1 || packet.len != 2256 then return false
  if !blobs.same request.head state.history[state.count - 1].head || !blobs.same request.head packet[1992..2024] || !blobs.same state.fs packet[8..24] || !blobs.same state.owner packet[40..1992] then return false
  if !blobs.same request.digest (sha256 packet[2088..2256]) then return false
  if let pair = accounts (issuer ()) state.origin request.recipient packet receipt then {
    if sealchallenge state.fs state.owner pair.recipient entry pending wrap then {
      request = Outstanding { }
      return true
    }
  }
  false
}

-- Recipient-side pinning is an explicit operation with the inviter's known
-- account ID and the confirmed local vault. The relay cannot pick either.
fn join keeper ref std.vault.Link, owner arr 16 byte, packet str, receipt str -> std.fs.Status = {
  let ready, local = std.vault.fsaccount keeper
  if ready != std.vault.Ok then return std.fs.Denied
  if let pair = accounts (issuer ()) owner local.id packet receipt then {
    if blobs.same pair.recipient.verifier local.verifier then return journal.bind pair.owner packet[0..2088]
  }
  std.fs.Denied
}
