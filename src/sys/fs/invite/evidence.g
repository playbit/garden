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
  for i in 0..membership.journal.current.count {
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
