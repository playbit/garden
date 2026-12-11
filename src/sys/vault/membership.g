-- The holder of the compartment Channel selects only items in that
-- compartment. Membership key material has its own authenticated row kind.
fn commitment secret str -> arr 32 byte = mac secret "garden.fs.epoch.commit.v1\0" ""

fn install c ref Compartment, name str, secret str -> std.vault.Status = {
  use std.vault
  let status = storelocal c name MEMBERSHIP (byte (u32 vault.EpochKey)) secret false
  if status != vault.Exists then return status
  var previous = buffer vault.VALUE_MAX byte
  let found = read c name MEMBERSHIP (byte (u32 vault.EpochKey)) previous
  var result = if found == vault.Damaged then vault.Damaged else vault.Exists
  if found == vault.Ok && previous.len == 32 then {
    var difference = byte 0
    for i in 0..32 { difference = difference | previous[i] ^ secret[i] }
    if difference == 0 then result = vault.Ok
  }
  erasebytes previous[0..previous.len]
  result
}

fn publickey role std.vault.FsRole, secret str, reply ref std.vault.FsReply -> std.vault.Status = {
  use std.vault
  if role == vault.OwnerKey || role == vault.WriterKey then {
    var publickey = arr 1952 byte
    if !std.mldsa.publickey secret publickey then return vault.Invalid
    for b in publickey { push reply.data b }
  } else if role == vault.RecipientKey then {
    var publickey = arr 1216 byte
    if !std.fs_wrap.publickey secret publickey then return vault.Invalid
    for b in publickey { push reply.data b }
  } else {
    let digest = commitment secret
    for b in digest { push reply.data b }
  }
  vault.Ok
}

fn sign role std.vault.FsRole, secret str, digest str, reply ref std.vault.FsReply -> std.vault.Status = {
  let context = std.vault.fsdomain role
  if context.len == 0 || digest.len != 32 then return std.vault.Invalid
  var randomness = arr 32 byte
  var signature = arr 3309 byte
  let signed = randombytes randomness && std.mldsa.sign secret context digest randomness signature
  erasebytes randomness
  if !signed then return std.vault.Invalid
  for b in signature { push reply.data b }
  std.vault.Ok
}

fn wrap q ref std.vault.FsRequest, secret str, reply ref std.vault.FsReply -> std.vault.Status = {
  if q.role != std.vault.EpochKey || q.data.len != 1216 then return std.vault.Invalid
  var coins = arr 64 byte
  var wrapped = arr 1169 byte
  let sealed = randombytes coins && std.fs_wrap.seal q.data q.context coins secret wrapped
  erasebytes coins
  if !sealed then return std.vault.Invalid
  for b in wrapped { push reply.data b }
  std.vault.Ok
}

fn importkey c ref Compartment, q ref std.vault.FsRequest, seed str -> std.vault.Status = {
  if q.role != std.vault.RecipientKey || q.to.len == 0 || q.data.len != 1169 then return std.vault.Invalid
  var epoch = arr 32 byte
  let opened = std.fs_wrap.open seed q.context q.data epoch
  let installed = if opened && same (commitment epoch) q.commitment then install c q.to epoch else std.vault.Invalid
  erasebytes epoch
  installed
}

-- The live account comes from the AP compartment's durable confirmation.
-- A caller names the account and verifier it saw when preparing the proof.
scrub fn attest seed str, id str, q ref std.vault.FsRequest, reply ref std.vault.FsReply -> bool = {
  use vault.sign
  let expanded = sign.expandseed seed
  let verifier = sign.basepoint expanded[0..32]
  if q.op == std.vault.AccountFs then {
    for b in id { push reply.data b }
    for b in verifier { push reply.data b }
    return true
  }
  if q.data.len != 81 || !same id q.data[0..16] || !same verifier q.data[16..48] then return false
  if let purpose = decode std.vault.FsProof q.data[48..49] then {
    let digest = std.vault.fsproof purpose id q.data[49..81]
    let proof = sign.signature seed digest
    for b in proof { push reply.data b }
    return true
  }
  false
}

fn currentaccount c ref Compartment, q ref std.vault.FsRequest, reply ref std.vault.FsReply -> std.vault.Status = {
  use std.vault
  if !c.filesystem || q.name.len != 0 || q.to.len != 0 || q.op == vault.AccountFs && q.data.len != 0 then return vault.Invalid
  if retirement.pending || tier.locator.phase != tier.READY then return vault.Absent
  var issuer = Compartment { account = true, label = tier.locator.label }
  enter issuer
  var identity = buffer vault.VALUE_MAX byte
  let found = read issuer "identity" DATA 0 identity
  if found != vault.Ok then return found
  if identity.len < 20 || identity[0] != 1 || identity[1] < 1 || identity[1] > 2 then return vault.Damaged
  let id = identity[2..18]
  if !same tier.locator.logical (std.account.storeid id) then return vault.Damaged
  var seed = buffer vault.VALUE_MAX byte
  let status = read issuer (std.account.signername identity[1]) KEY (purposeof vault.Signs) seed
  var result = status
  if status == vault.Ok then {
    if seed.len != 32 then result = vault.Damaged else if !attest seed id q reply then result = vault.Invalid
  }
  erasebytes seed[0..seed.len]
  result
}

-- A row gets a fresh salt every time its sealed value changes. Include both
-- signing slots so a slot switch or a missing signer invalidates the result.
fn rowstamp c ref Compartment, name str, out ref buffer 256 byte -> bool = {
  let i = find c (nametag c name)
  if i < 0 then {
    push out 0
    return false
  }
  let rows = itemrows c
  let r = ref rows[i]
  push out 1
  push out r.kind
  push out r.purpose
  for b in r.salt { push out b }
  true
}

-- The tier allocates a fresh private Space after sign-out, even when
-- the same account and the same device credentials return.
fn stamp c ref Compartment, q ref std.vault.FsRequest, reply ref std.vault.FsReply -> std.vault.Status = {
  use std.vault
  if !c.filesystem || q.role != vault.WriterKey || q.name.len == 0 || q.to.len == 0 || q.data.len != 16 then return vault.Invalid
  if retirement.pending || tier.locator.phase != tier.READY || !same tier.locator.logical (std.account.storeid q.data) then return vault.Absent
  var issuer = Compartment { account = true, label = tier.locator.label }
  enter issuer
  var state = buffer 256 byte
  for b in issuer.owner { push state b }
  for b in c.owner { push state b }
  for b in tier.locator.logical { push state b }
  for b in tier.locator.physical { push state b }
  if !rowstamp c q.name state || !rowstamp c q.to state then return vault.Absent
  let selection = sha256 state
  if !rowstamp issuer "identity" state then return vault.Absent
  for slot in 1..std.account.KEYSLOTS + 1 {
    let _ = rowstamp issuer (std.account.signername (byte slot)) state
  }
  let stamp = vault.FsStamp { selection, sha256 state }
  for b in encode stamp { push reply.data b }
  vault.Ok
}

fn serve c ref Compartment, q ref std.vault.FsRequest, reply ref std.vault.FsReply -> std.vault.Status = {
  use std.vault
  let available = ready ()
  if available != vault.Ok then return available
  if c.account || q.serial == 0 then return vault.Invalid
  if q.op == vault.AccountFs || q.op == vault.AttestFs then return currentaccount c q reply
  if q.op == vault.StampFs then return stamp c q reply
  if q.name.len == 0 || q.op == vault.OpenChallengeFs && !c.filesystem then return vault.Invalid
  if q.op != vault.ImportFs && q.to.len != 0 then return vault.Invalid
  let purpose = byte (u32 q.role)
  if q.op == vault.GenerateFs then {
    if q.data.len != 0 then return vault.Invalid
    var seed = arr 32 byte
    let saved = if randombytes seed then storelocal c q.name MEMBERSHIP purpose seed false else vault.Invalid
    erasebytes seed
    return saved
  }
  var secret = buffer vault.VALUE_MAX byte
  let found = read c q.name MEMBERSHIP purpose secret
  let result = if found != vault.Ok then found else if secret.len != 32 then vault.Damaged else usekey c q secret reply
  erasebytes secret[0..secret.len]
  result
}

fn usekey c ref Compartment, q ref std.vault.FsRequest, secret str, reply ref std.vault.FsReply -> std.vault.Status = {
  use std.vault
  match q.op {
    vault.AccountFs => vault.Invalid
    vault.AttestFs => vault.Invalid
    vault.StampFs => vault.Invalid
    vault.OpenChallengeFs => {
      if q.role != vault.RecipientKey then return vault.Invalid
      var nonce = arr 32 byte
      if !std.fs_wrap.openchallenge secret q.context q.data nonce then return vault.Invalid
      for b in nonce { push reply.data b }
      erasebytes nonce
      vault.Ok
    }
    vault.GenerateFs => vault.Invalid
    vault.PublicFs => if q.data.len == 0 then publickey q.role secret reply else vault.Invalid
    vault.SignFs => sign q.role secret q.data reply
    vault.WrapFs => wrap q secret reply
    vault.ImportFs => importkey c q secret
    vault.WorkingFs => {
      if q.role != vault.EpochKey || q.data.len != 1 then return vault.Invalid
      if q.data[0] < byte vault.PolicyKey || q.data[0] > byte vault.PayloadKey then return vault.Invalid
      let result = mac secret "garden.fs.epoch.working.v1\0" q.data
      for b in result { push reply.data b }
      vault.Ok
    }
  }
}
