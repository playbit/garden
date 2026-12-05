-- An accepted Playbit offer authenticates both account verifiers. Keep a
-- copy for future devices which did not witness that original exchange.
const SIZE int = 2256 + 168

const LIMIT int = membership.DEVICES * (48 + SIZE)

fn same a std.vault.FsAccount, b std.vault.FsAccount -> bool = blobs.same a.id b.id && blobs.same a.verifier b.verifier

fn key account std.vault.FsAccount -> std.fs.Digest = {
  var bytes = buffer byte
  membership.append bytes "garden.fs.accepted.verifier.v1"
  membership.append bytes membership.journal.current.fs
  membership.append bytes (encode account)
  sha256 bytes
}

fn authentic issuer std.fs.Digest, bytes str, account std.vault.FsAccount -> bool = {
  use membership.journal
  if bytes.len != SIZE || !blobs.same bytes[8..24] journal.current.fs || !blobs.same bytes[40..1992] journal.current.owner then return false
  if let pair = membership.consent.accounts issuer journal.current.origin bytes[2112..2128] bytes[0..2256] bytes[2256..SIZE] then return same pair.owner account || same pair.recipient account
  false
}

fn retained issuer std.fs.Digest, signer std.vault.FsAccount, proof view byte -> bool = {
  archive.readexact (key signer) 0 proof SIZE == std.fs.Ok && authentic issuer proof signer
}

fn remember pair membership.consent.Accounts, packet str, receipt str -> bool = {
  var bytes = buffer byte
  membership.append bytes packet
  membership.append bytes receipt
  var subjects = buffer std.vault.FsAccount
  push subjects pair.owner
  push subjects pair.recipient
  for account in subjects {
    let k = key account
    var probe = arr 1 byte
    let size = recordread k 0 probe[0..0]
    if size == -66 then {
      if membership.journal.write k bytes true != std.fs.Ok then return false
    } else {
      var stored = arr SIZE byte
      if size != SIZE || !retained (membership.consent.issuer ()) account stored then return false
    }
  }
  true
}

-- The live exchange just retained the accepting pair. Check that every
-- other signer in the history has transferable evidence before committing.
fn available pair membership.consent.Accounts -> bool = {
  var first = FounderProof { }
  if !founder (membership.consent.issuer ()) first then return false
  for i in 1..membership.journal.current.count {
    for member in membership.journal.current.history[i].devices {
      let signer = std.vault.FsAccount { member.entry.account, member.verifier }
      if same signer pair.owner || same signer pair.recipient then continue
      var saved = arr SIZE byte
      if !retained (membership.consent.issuer ()) signer saved then return false
    }
  }
  true
}

fn directory issuer std.fs.Digest, policy ref membership.Policy, out ref buffer byte -> bool = {
  var accounts = buffer std.vault.FsAccount
  for member in policy.devices {
    let signer = std.vault.FsAccount { member.entry.account, member.verifier }
    var known = false
    for a in accounts { if same a signer then known = true }
    if known then continue
    push accounts signer
    membership.append out (encode signer)
    var saved = arr SIZE byte
    if !retained issuer signer saved then return false
    membership.append out saved
  }
  accounts.len > 0
}

fn verified issuer std.fs.Digest, bytes str, accounts ref buffer std.vault.FsAccount -> bool = {
  var pos = 0
  while pos < bytes.len {
    if bytes.len - pos < 48 + SIZE || accounts.len == membership.DEVICES then return false
    let signer = try decode std.vault.FsAccount bytes[pos..pos + 48]
    pos = pos + 48
    for a in accounts { if same a signer then return false }
    if !authentic issuer bytes[pos..pos + SIZE] signer then return false
    pos = pos + SIZE
    push accounts signer
  }
  accounts.len > 0
}

type FounderProof = rec original arr 32 byte, certificate arr 64 byte, accepted arr SIZE byte

-- The first successor retains the accepting founder's device certificate.
-- It covers the original filesystem, account, writer key and wrapping key.
fn founder issuer std.fs.Digest, out ref FounderProof -> bool = {
  use membership.journal
  if journal.current.count < 2 then return false
  let genesis = ref journal.current.history[0]
  let successor = ref journal.current.history[1]
  if !genesis.complete || genesis.devices.len != 1 || !successor.complete then return false
  let index = membership.device successor genesis.devices[0].id
  if index < 0 || !blobs.same genesis.devices[0].entry.account journal.current.origin then return false
  let account = std.vault.FsAccount { journal.current.origin, successor.devices[index].verifier }
  if !retained issuer account out.accepted || !blobs.same out.accepted[1992..2024] genesis.head then return false
  out.original = genesis.devices[0].verifier
  out.certificate = successor.devices[index].entry.certificate
  true
}

fn foundingproof issuer std.fs.Digest, head std.fs.Digest, bytes str, accounts ref buffer std.vault.FsAccount -> opt membership.journal.FounderCertificate = {
  use membership.journal
  if bytes.len != 96 + SIZE then return None
  let packet = bytes[96..2352]
  if !blobs.same packet[8..24] journal.current.fs || !blobs.same packet[40..1992] journal.current.owner || !blobs.same packet[1992..2024] head then return None
  if let pair = membership.consent.accounts issuer journal.current.origin packet[2112..2128] packet bytes[2352..bytes.len] then {
    push accounts std.vault.FsAccount { journal.current.origin, try decode arr 32 byte bytes[0..32] }
    return Some journal.FounderCertificate { pair.owner.verifier, try decode arr 64 byte bytes[32..96] }
  }
  None
}
