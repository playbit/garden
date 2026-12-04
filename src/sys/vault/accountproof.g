-- The host or Home deposits one recovered credential into a sign-in slot.
-- The complete package is authenticated as one local vault row.
const MAGIC str = "GAC1"

const SIZE int = 68

fn valid encoded str -> bool = encoded.len == SIZE && same encoded[0..4] MAGIC && !same encoded[4..20] (arr 16 byte)

scrub fn signboth ed str, pq str, account str, transcript str, randomness str, out ref std.vault.AccountReply -> bool = {
  if ed.len != 32 || pq.len != 32 || account.len != 16 then return false
  let expanded = sign.expandseed ed
  let edkey = sign.basepoint expanded[0..32]
  var public = arr 1952 byte
  if !std.mldsa.publickey pq public then return false
  var input = buffer 2688 byte
  for b in std.ap.ACCOUNT_DOMAIN { push input b }
  push input 0
  for b in account { push input b }
  push input 1
  for b in edkey { push input b }
  for b in public { push input b }
  for b in transcript { push input b }
  let digest = sha256 input
  var signature = arr 3309 byte
  if !std.mldsa.sign pq std.ap.ACCOUNT_DOMAIN digest randomness signature then return false
  out.account = try decode arr 16 byte account
  push out.data 1
  for b in sign.signature ed digest { push out.data b }
  for b in signature { push out.data b }
  true
}

fn prove c ref Compartment, q ref std.vault.Request, reply ref std.vault.AccountReply -> std.vault.Status = {
  use std.vault std.ap
  if !c.account || q.serial == 0 || q.to.len != 0 || q.purpose != vault.Plain || !std.quic.x509.dnsname q.info || q.data.len < 34 then return vault.Invalid
  let slot = if same q.name (std.account.keyname 1) then 1 else if same q.name (std.account.keyname 2) then 2 else 0
  if slot == 0 then return vault.Invalid
  let available = ready ()
  if available != vault.Ok then return available
  if retirement.pending then return vault.Absent
  let login = if q.data[0] == 1 then ap.EmailLogin else ap.BlobLogin
  let end = q.data.len - 32
  let identity = q.data[1..end]
  if login == ap.EmailLogin then {
    if identity.len > 254 then return vault.Invalid
    for b in identity { if b == 0 then return vault.Invalid }
  } else if q.data[0] != 2 || identity.len != 16 then return vault.Invalid
  let message = ap.transcript q.info identity login q.data[end..q.data.len]
  let place = find c (nametag c q.name)
  if place < 0 then return vault.Absent
  let row = ref kept.rows[place]
  var ed = buffer vault.VALUE_MAX byte
  let found = read c (std.account.signername (byte slot)) KEY (purposeof vault.Signs) ed
  var status = found
  if found == vault.Ok then {
    status = vault.Invalid
    if ed.len != 32 then status = vault.Damaged else if row.kind == DEPOSITED || row.kind == KEY then {
      for b in sign.signature ed message { push reply.data b }
      status = vault.Ok
    } else if row.kind == DUAL_ACCOUNT then {
      var encoded = buffer vault.VALUE_MAX byte
      status = readrow c row encoded
      if status == vault.Ok then {
        status = vault.Invalid
        if valid encoded && (login != ap.BlobLogin || same identity encoded[4..20]) then {
          var randomness = arr 32 byte
          if !randombytes randomness then status = vault.Full else if signboth ed encoded[36..68] encoded[4..20] message randomness reply then status = vault.Ok
        }
      }
      erasebytes encoded[0..encoded.len]
    }
  }
  erasebytes ed[0..ed.len]
  status
}
