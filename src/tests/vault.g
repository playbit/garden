-- tests.vault: the vault's operations, sealing, limits and port records in
-- one cell (docs/vault.md). It calls sys.vault's own functions, so the
-- root it writes is this test's and no vault cell's. Boot it twice on one
-- store. The first boot makes the instance key and leaves items. The
-- second stays locked on a root of another version, fails to open the
-- items with another device secret, opens them with the first, resets,
-- and leaves the root empty for the next pair of boots.
--   ./run.sh _build/tests/vault.g.bin
-- run: vault: first boot passed
-- run: vault: second boot passed, on the next boot

fn hexsame bytes str, hex str -> bool = {
  let digits = "0123456789abcdef"
  if hex.len != 2 * bytes.len then return false
  for i in 0..bytes.len {
    if digits[int (bytes[i] >> 4)] != hex[2 * i] || digits[int (bytes[i] & 15)] != hex[2 * i + 1] then return false
  }
  true
}

fn unhex hex str, out view byte = {
  let digits = "0123456789abcdef"
  for i in 0..hex.len {
    for k in 0..16 { if digits[k] == hex[i] then out[i / 2] = out[i / 2] * 16 + byte k }
  }
}

fn devicesecret seed byte -> arr 32 byte = {
  var secret = arr 32 byte
  for i in 0..32 { secret[i] = seed + byte i }
  secret
}

fn accountkey -> arr 16 byte = {
  var key = arr 16 byte
  for i in 0..16 { key[i] = byte i }
  key
}

-- The transcript and proof of ap/testdata/v3.json, which Node generated
-- from the account key 00 01 .. 0f (tests/fixtures/ap-store/ap_vector.g).
fn transcript -> buffer 128 byte = {
  var message = buffer 128 byte
  for b in "garden.ap.email.v2\0localhost\0alice@example.invalid\0" { push message b }
  for i in 0..32 { push message (byte (96 + i)) }
  message
}

const PROOF str = "52255584a583419a95f4c8c2741648d9d9cc87e45fd18a4184624eb7029b3d4bdaae88ad5c89977c3b47f0fd0629d17fde735a80ef04cdb423c3f316b096c003"

fn enroll slot int, label str, account bool = {
  use sys.vault
  vault.compartments[slot] = vault.Compartment { live = true, account = account }
  for b in label { push vault.compartments[slot].label b }
  if vault.state == vault.Open then vault.enter vault.compartments[slot]
}

fn ask slot int, op std.vault.Op, name str, data str -> std.vault.Reply = {
  var q = try std.vault.request op name data
  sys.vault.serve sys.vault.compartments[slot] q
}

fn status slot int, op std.vault.Op, name str, data str -> std.vault.Status = (ask slot op name data).status

fn keep slot int, name str, secret str, purpose std.vault.Use -> std.vault.Status = {
  var q = try std.vault.request std.vault.Keep name secret
  q.purpose = purpose
  (sys.vault.serve sys.vault.compartments[slot] q).status
}

fn expand slot int, source str, to str, purpose std.vault.Use -> std.vault.Status = {
  var q = try std.vault.request std.vault.Expand source "app.playbit.account-key.v1"
  q.purpose = purpose
  for b in to { push q.to b }
  for b in "app.playbit.account.signing.v1" { push q.info b }
  (sys.vault.serve sys.vault.compartments[slot] q).status
}

fn row slot int, name str -> int = sys.vault.find sys.vault.compartments[slot] (sys.vault.nametag sys.vault.compartments[slot] name)

fn used -> int = {
  var n = 0
  for i in 0..sys.vault.ROWS { if sys.vault.kept.rows[i].used then n = n + 1 }
  n
}

-- The stored root's keys and sealing, against what Node's crypto makes of
-- docs/vault.md's table: a root written before a change of the vault must
-- open after it. The device secret is 01 to 20, the slot's salt a0 to bf,
-- the instance key 40 to 5f, the compartment "account", and the item
-- "identity", data with the salt c0 to df and the value "a stored value".
fn format = {
  use sys.vault
  let saved = vault.instance
  let held = vault.device
  for i in 0..32 { vault.device[i] = byte (1 + i) }
  var slot = vault.Slot { kind = vault.DEVICE }
  for i in 0..32 { slot.salt[i] = byte (160 + i) }
  unhex "04d811c1df79a69e66dd51371d7463ef8fe4da356979bd3fdb351c830acebc3999f96e1733d8fd9f4a2e20bb6b59882b" slot.wrapped[0..48]
  assert vault.unwrap slot
  for i in 0..32 { assert vault.instance[i] == byte (64 + i) }
  var c = vault.Compartment { live = true, account = true }
  for b in "account" { push c.label b }
  vault.enter c
  assert hexsame c.key "c092dda8c7f7a45c4e867b240189e0d8b14b33d69e8ca77b96351f14cb358d2f"
  assert hexsame c.owner "dd4bebaa05a113206570e2e2fcdada19"
  var item = vault.Row { used = true, kind = vault.DATA, size = 14 }
  item.name = vault.nametag c "identity"
  assert hexsame item.name "98e5a421480d5c7f538099da4007379390cc0f73e88c1abc3ae2214f77153b09"
  for i in 0..32 { item.salt[i] = byte (192 + i) }
  unhex "3ed848919eb4d53c9ed00c268b8b599436e596f56b71760b29aeb497820c" item.sealed[0..30]
  var value = arr 14 byte
  assert vault.unseal c item value[0..14] && vault.same value "a stored value"
  vault.instance = saved
  vault.device = held
}

-- A deposit is a key of 16 to 64 bytes for the account's compartment,
-- whichever that is, and for no other.
fn deposits = {
  use std.vault
  let key = accountkey ()
  var long = arr 65 byte
  assert sys.vault.deposit "tiny" key[0..15] == vault.Invalid
  assert sys.vault.deposit "long" long == vault.Invalid
  sys.vault.compartments[0].account = false
  assert sys.vault.deposit "moved" key == vault.Invalid
  sys.vault.compartments[1].account = true
  assert sys.vault.deposit "moved" key == vault.Ok
  assert status 0 vault.Derive "moved" "context" == vault.Absent
  assert status 1 vault.Derive "moved" "context" == vault.Ok
  assert status 1 vault.Forget "moved" "" == vault.Ok
  sys.vault.compartments[1].account = false
  sys.vault.compartments[0].account = true
}

-- The account key becomes a signing seed inside the vault, and the proof
-- is the one an independent signer made.
fn vector = {
  use std.vault
  let key = accountkey ()
  assert sys.vault.deposit "key" key == vault.Ok
  assert sys.vault.deposit "key" key == vault.Exists
  assert expand 0 "key" "seed" vault.Signs == vault.Ok
  assert expand 0 "key" "seed" vault.Signs == vault.Exists
  assert expand 0 "seed" "other" vault.Signs == vault.Absent
  assert expand 0 "key" "plain" vault.Plain == vault.Invalid
  let signed = ask 0 vault.Sign "seed" (transcript ())
  assert signed.status == vault.Ok && hexsame signed.data PROOF
  assert std.quic.ed25519.verify (sys.vault.sign.basepoint (clamped ())) (transcript ()) signed.data
  let token = "a resume token of thirty-two b.."
  let derived = ask 0 vault.Derive "key" token
  let expected = std.quic.crypto.hmac key token
  assert derived.status == vault.Ok && sys.vault.same derived.data expected
  assert status 0 vault.Sign "key" "m" == vault.Absent
  assert status 0 vault.Derive "seed" "m" == vault.Absent
}

-- The public key of the vector's seed, from the same derivation outside the vault.
fn clamped -> arr 32 byte = {
  use std.quic.sha512 std.quic.crypto
  let prk = crypto.hmac "app.playbit.account-key.v1" (accountkey ())
  var info = buffer 64 byte
  for b in "app.playbit.account.signing.v1" { push info b }
  push info 1
  let seed = crypto.hmac prk info
  var hash = sha512.start ()
  sha512.update hash seed
  let expanded = sha512.finish hash
  var scalar = arr 32 byte
  for i in 0..32 { scalar[i] = expanded[i] }
  scalar[0] = scalar[0] & 248
  scalar[31] = scalar[31] & 63 | 64
  scalar
}

-- Data items read back. A key item is used by reference and no read
-- returns it. Another compartment sees neither, under the same names.
fn items = {
  use std.vault
  assert status 0 vault.Get "note" "" == vault.Absent
  assert status 0 vault.Put "note" "first" == vault.Ok
  assert status 0 vault.Put "note" "the second value" == vault.Ok
  let got = ask 0 vault.Get "note" ""
  assert got.status == vault.Ok && sys.vault.same got.data "the second value"
  assert status 0 vault.Put "" "x" == vault.Invalid
  assert status 0 vault.Put "empty" "" == vault.Ok
  let none = ask 0 vault.Get "empty" ""
  assert none.status == vault.Ok && none.data.len == 0
  assert status 0 vault.Forget "empty" "" == vault.Ok
  assert status 0 vault.Forget "empty" "" == vault.Absent
  assert status 0 vault.Deposit "x" "0123456789abcdef" == vault.Invalid
  assert status 0 vault.Reset "" "" == vault.Invalid
  let seed = devicesecret 7
  assert keep 0 "signer" seed vault.Signs == vault.Ok
  assert keep 0 "signer" seed vault.Signs == vault.Exists
  assert keep 0 "short" seed[0..31] vault.Signs == vault.Invalid
  assert keep 0 "weak" seed[0..15] vault.Derives == vault.Invalid
  assert keep 0 "plain" seed vault.Plain == vault.Invalid
  assert status 0 vault.Get "signer" "" == vault.Absent
  assert status 0 vault.Put "signer" "over" == vault.Exists
  assert keep 0 "note" seed vault.Derives == vault.Exists
  assert status 0 vault.Sign "signer" "message" == vault.Ok
  assert status 1 vault.Get "note" "" == vault.Absent
  assert status 1 vault.Sign "signer" "message" == vault.Absent
  assert status 1 vault.Put "note" "theirs" == vault.Ok
  assert sys.vault.same (ask 0 vault.Get "note" "").data "the second value"
}

-- A row whose kind and use say data would give a key item to get. The
-- tag binds both, and the name. Another compartment's sealed bytes under
-- this one's name open with no key here.
fn tampered = {
  use sys.vault
  let signer = row 0 "signer"
  let note = row 0 "note"
  assert signer >= 0 && note >= 0
  vault.kept.rows[signer].kind = vault.DATA
  assert status 0 std.vault.Get "signer" "" == std.vault.Absent
  vault.kept.rows[signer].purpose = 0
  let leaked = ask 0 std.vault.Get "signer" ""
  assert leaked.status == std.vault.Damaged && leaked.data.len == 0
  vault.kept.rows[signer].kind = vault.KEY
  vault.kept.rows[signer].purpose = vault.purposeof std.vault.Derives
  assert status 0 std.vault.Derive "signer" "context" == std.vault.Damaged
  vault.kept.rows[signer].purpose = vault.purposeof std.vault.Signs
  assert status 0 std.vault.Sign "signer" "message" == std.vault.Ok
  let saved = vault.kept.rows[note]
  vault.kept.rows[note].name = vault.kept.rows[signer].name
  vault.kept.rows[signer].used = false
  assert status 0 std.vault.Get "signer" "" == std.vault.Damaged
  vault.kept.rows[signer].used = true
  vault.kept.rows[note] = saved
  let theirs = row 1 "note"
  let kept = vault.kept.rows[theirs]
  vault.kept.rows[theirs].salt = saved.salt
  vault.kept.rows[theirs].sealed = saved.sealed
  vault.kept.rows[theirs].size = saved.size
  assert status 1 std.vault.Get "note" "" == std.vault.Damaged
  vault.kept.rows[theirs] = kept
  vault.kept.rows[note].sealed[3] = vault.kept.rows[note].sealed[3] ^ 1
  assert status 0 std.vault.Get "note" "" == std.vault.Damaged
  vault.kept.rows[note] = saved
  assert vault.same (ask 0 std.vault.Get "note" "").data "the second value"
}

-- A full compartment refuses and keeps what it has.
fn limits = {
  use std.vault
  var big = arr 1024 byte
  for i in 0..1024 { big[i] = byte (i % 251) }
  assert status 2 vault.Put "a" big == vault.Ok
  assert status 2 vault.Put "b" big == vault.Ok
  assert status 2 vault.Put "c" big == vault.Ok
  assert status 2 vault.Put "d" big == vault.Ok
  assert status 2 vault.Put "e" "x" == vault.Full
  assert status 2 vault.Put "a" big[0..1023] == vault.Ok
  assert status 2 vault.Put "e" "x" == vault.Ok
  assert status 2 vault.Put "e" "xy" == vault.Full
  assert sys.vault.same (ask 2 vault.Get "e" "").data "x"
  let low = "abcde"
  for i in 0..5 { assert status 2 vault.Forget low[i..i + 1] "" == vault.Ok }
  let names = "0123456789ABCDEFG"
  for i in 0..16 { assert status 2 vault.Put names[i..i + 1] "v" == vault.Ok }
  assert status 2 vault.Put names[16..17] "v" == vault.Full
  assert status 2 vault.Put names[3..4] "w" == vault.Ok
  for i in 0..16 { assert status 2 vault.Forget names[i..i + 1] "" == vault.Ok }
}

-- The unlock source's records, split across port messages, and the
-- client and control loops over their Channels.
fn channels secret str = {
  use std.vault
  let toport, portin = channel arr byte 4
  let portout, fromport = channel arr byte 4
  let opening, waiting = channel bool
  sys.vault.state = sys.vault.Waiting
  sys.vault.gate = Some opening
  let tovault, requests = channel arr byte 2
  let replies, fromvault = channel arr byte 2
  let tocontrol, commands = channel arr byte 2
  let answers, fromcontrol = channel arr byte 2
  let _ = spawn coro sys.vault.client 0 sys.vault.compartments[0].generation requests replies (clone waiting)
  let _ = spawn coro sys.vault.control commands answers waiting
  let _ = spawn coro sys.vault.host portin portout
  var link = vault.link (clone tovault) (clone fromvault)
  var admin = vault.link tocontrol fromcontrol
  let early = spawn coro waits (vault.share link)
  var record = buffer 64 byte
  push record 0
  push record 37
  push record sys.vault.PORT_DEVICE
  for b in "tag1" { push record b }
  for b in secret { push record b }
  try send toport (copy record[0..9])
  yield ()
  assert sys.vault.state == sys.vault.Waiting
  try send toport (copy record[9..39])
  let opened = try recv fromport
  assert opened.len == 8 && opened[1] == 6 && opened[2] == sys.vault.PORT_DEVICE && opened[3] == 0 && sys.vault.same opened[4..8] "tag1"
  assert try await early == vault.Ok
  var other = buffer 64 byte
  push other 0
  push other 37
  push other sys.vault.PORT_DEVICE
  for b in "tag3" { push other b }
  for i in 0..32 { push other (byte (200 + i)) }
  try send toport (copy other[0..other.len])
  let another = try recv fromport
  assert another[3] == byte (u32 vault.Locked) && sys.vault.same another[4..8] "tag3" && sys.vault.state == sys.vault.Open
  try send toport (copy record[0..39])
  let again = try recv fromport
  assert again[3] == 0 && sys.vault.state == sys.vault.Open
  assert vault.put link "wire" "over a Channel" == vault.Ok
  let _, wire = vault.get link "wire"
  assert sys.vault.same wire "over a Channel"
  assert vault.forget link "wire" == vault.Ok
  assert vault.outcome admin (vault.submit admin vault.Deposit vault.Plain "wired" "" (accountkey ()) "") == vault.Ok
  assert vault.outcome admin (vault.submit admin vault.Deposit vault.Plain "wired" "" (accountkey ()) "") == vault.Exists
  assert vault.expand link "wired" "salt" "info" "wiredseed" vault.Signs == vault.Ok
  let signed, _ = vault.sign link "wiredseed" "message"
  let derived, _ = vault.derive link "wired" "context"
  let misused, _ = vault.sign link "wired" "message"
  assert signed && derived && !misused
  assert vault.put link "a name longer than sixty-four bytes is no name the vault will ever keep" "x" == vault.Invalid
  assert vault.forget link "wired" == vault.Ok && vault.forget link "wiredseed" == vault.Ok
  assert vault.outcome admin (vault.submit admin vault.Put vault.Plain "wire" "" "refused" "") == vault.Invalid
  try send tovault (copy "not a request")
  let refused = try decode vault.Reply (try recv fromvault)
  assert refused.status == vault.Invalid
  var headless = buffer 64 byte
  push headless 0
  push headless 26
  push headless sys.vault.PORT_DEPOSIT
  for b in "tag2" { push headless b }
  push headless 4
  for b in "port" { push headless b }
  for b in accountkey () { push headless b }
  try send toport (copy headless[0..headless.len])
  let stored = try recv fromport
  assert stored[2] == sys.vault.PORT_DEPOSIT && stored[3] == byte (u32 vault.Ok) && sys.vault.same stored[4..8] "tag2"
  try send toport (copy headless[0..headless.len])
  assert (try recv fromport)[3] == byte (u32 vault.Exists)
  let ported, _ = vault.derive link "port" "context"
  assert ported && vault.forget link "port" == vault.Ok
}

-- A device record with no secret, as a runner that has none writes it:
-- the vault stays locked, says so, and answers the request it held. The
-- coroutines of channels end first, since the port reader's end locks a
-- waiting vault too.
fn nosecret = {
  use sys.vault
  yield ()
  yield ()
  let toport, portin = channel arr byte 4
  let portout, fromport = channel arr byte 4
  let opening, waiting = channel bool
  vault.state = vault.Waiting
  vault.gate = Some opening
  let tovault, requests = channel arr byte 2
  let replies, fromvault = channel arr byte 2
  let _ = spawn coro vault.client 0 vault.compartments[0].generation requests replies waiting
  let _ = spawn coro vault.host portin portout
  var link = std.vault.link tovault fromvault
  let held = spawn coro waits (std.vault.share link)
  var record = buffer 8 byte
  push record 0
  push record 5
  push record vault.PORT_DEVICE
  for b in "tag0" { push record b }
  var oversize = buffer 8 byte
  push oversize 0
  push oversize (byte (vault.PORT_RECORD_MAX + 1))
  push oversize vault.PORT_DEVICE
  try send toport (copy oversize[0..oversize.len])
  yield ()
  assert vault.state == vault.Waiting
  try send toport (copy record[0..record.len])
  yield ()
  yield ()
  assert vault.state == vault.Shut
  let answer = try recv fromport
  assert answer.len == 8 && answer[2] == vault.PORT_DEVICE && answer[3] == byte (u32 std.vault.Locked) && vault.same answer[4..8] "tag0"
  assert try await held == std.vault.Locked
}

-- An unlock source that ends without a word: a waiting vault locks and
-- answers the request it held.
fn portends = {
  use sys.vault
  yield ()
  yield ()
  let toport, portin = channel arr byte 4
  let portout, _ = channel arr byte 4
  let opening, waiting = channel bool
  vault.state = vault.Waiting
  vault.gate = Some opening
  let tovault, requests = channel arr byte 2
  let replies, fromvault = channel arr byte 2
  let _ = spawn coro vault.client 0 vault.compartments[0].generation requests replies waiting
  let _ = spawn coro vault.host portin portout
  var link = std.vault.link tovault fromvault
  let held = spawn coro waits (std.vault.share link)
  yield ()
  assert vault.state == vault.Waiting
  drop toport
  yield ()
  yield ()
  assert vault.state == vault.Shut
  assert try await held == std.vault.Locked
}

fn waits v std.vault.Link -> std.vault.Status = {
  var link = v
  let status, _ = std.vault.get link "note"
  status
}

fn first = {
  use sys.vault
  assert status 0 std.vault.Put "note" "early" == std.vault.Locked
  assert vault.deposit "key" (accountkey ()) == std.vault.Locked
  assert vault.fresh () == std.vault.Locked
  vault.unlock (devicesecret 1)
  assert vault.state == vault.Open && vault.kept.version == vault.VERSION
  format ()
  items ()
  vector ()
  deposits ()
  tampered ()
  limits ()
  channels (devicesecret 1)
  nosecret ()
  portends ()
  print "vault: first boot passed\n"
}

-- The account proof opens its entire credential before choosing a suite.
fn credentialproof name str, account str = {
  use sys.vault
  let registered = row 0 name
  assert registered >= 0
  let c = ref vault.compartments[0]
  var q = try std.vault.request std.vault.SignAccount name ""
  q.serial = 1
  for b in "localhost" { push q.info b }
  for b in "alice@example.invalid" { push q.data b }
  for b in arr 32 byte { push q.data b }
  var proof = std.vault.AccountReply { }
  assert vault.account_proof.prove c q proof == std.vault.Ok
  assert proof.data.len == 3374 && vault.same proof.account account
  let stored = ref vault.kept.rows[registered]
  let kind = stored.kind
  stored.kind = vault.DEPOSITED
  var damaged = std.vault.AccountReply { }
  assert vault.account_proof.prove c q damaged == std.vault.Damaged && damaged.data.len == 0
  stored.kind = kind
}

fn second = {
  use sys.vault std.account
  vault.kept.version = vault.ACCOUNT_VERSION + 1
  vault.unlock (devicesecret 1)
  assert vault.state == vault.Shut
  vault.kept.version = vault.VERSION
  vault.unlock (devicesecret 2)
  assert vault.state == vault.Shut
  assert status 0 std.vault.Get "note" "" == std.vault.Locked
  assert status 0 std.vault.Forget "note" "" == std.vault.Locked
  vault.unlock (devicesecret 1)
  assert vault.state == vault.Open
  assert vault.same (ask 0 std.vault.Get "note" "").data "the second value"
  assert vault.same (ask 1 std.vault.Get "note" "").data "theirs"
  let signed = ask 0 std.vault.Sign "seed" (transcript ())
  assert signed.status == std.vault.Ok && hexsame signed.data PROOF
  var fsrole = vault.Compartment { filesystem = true }
  for b in "fs" { push fsrole.label b }
  vault.enter fsrole
  assert vault.storelocal fsrole "epoch" vault.MEMBERSHIP (byte (u32 std.vault.EpochKey)) (arr 32 byte) false == std.vault.Ok
  assert vault.kept.version == vault.MEMBERSHIP_VERSION
  var encoded = arr 68 byte
  for i in 0..4 { encoded[i] = account.DUAL_MAGIC[i] }
  assert vault.deposit (account.keyname 2) encoded == std.vault.Invalid
  assert vault.kept.version == vault.MEMBERSHIP_VERSION
  for i in 4..68 { encoded[i] = byte i }
  assert vault.deposit (account.keyname 2) encoded == std.vault.Ok
  assert vault.kept.version == vault.ACCOUNT_VERSION
  assert vault.storelocal fsrole "second epoch" vault.MEMBERSHIP (byte (u32 std.vault.EpochKey)) (arr 32 byte) false == std.vault.Ok
  assert vault.kept.version == vault.ACCOUNT_VERSION
  vault.state = vault.Shut
  vault.unlock (devicesecret 1)
  assert vault.state == vault.Open && vault.kept.version == vault.ACCOUNT_VERSION
  assert status 0 std.vault.Derive (account.keyname 2) "reopen" == std.vault.Ok
  credentialproof (account.keyname 2) encoded[4..20]
  assert vault.same (ask 1 std.vault.Get "note" "").data "theirs"
  var q = std.vault.Request { op = std.vault.Reset }
  assert used () > 1
  assert (vault.govern q).status == std.vault.Ok
  assert vault.state == vault.Open && used () == 0
  for row in vault.kept.filesystem { assert !row.used }
  assert status 0 std.vault.Get "note" "" == std.vault.Absent
  assert status 0 std.vault.Sign "seed" "m" == std.vault.Absent
  assert status 0 std.vault.Put "note" "after the reset" == std.vault.Ok
  assert used () == 1
  vault.kept = vault.Kept { }
  commit vault.kept
  print "vault: second boot passed\n"
}

fn main = {
  enroll 0 "account" true
  enroll 1 "other" false
  enroll 2 "limits" false
  if sys.vault.kept.version == 0 then first () else second ()
}
