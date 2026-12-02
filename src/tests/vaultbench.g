-- tests.vaultbench: what the vault's operations take from another cell,
-- beside the signature a cell made for itself before the vault had the
-- key (docs/measurements/vault-signing.md). A spawned cell runs the
-- vault's own client loop on a Channel to this one. Each line is the
-- median, least and most of 50 calls after one that is not counted. The
-- message is the size of a login transcript. The caller's own signature
-- is as std.ap.sign.signature made it: the seed from the account key by
-- two HMACs, then Ed25519.
--   ./run.sh incognito=1 _build/tests/vaultbench.g.bin
-- run: vaultbench: signature in the caller's cell: <us> us (<us> to <us>)
-- run: vaultbench: sign through the vault: <us> us (<us> to <us>)
-- run: vaultbench: derive through the vault: <us> us (<us> to <us>)
-- run: vaultbench: get of an absent name: <us> us (<us> to <us>)
-- run: vaultbench: put of 528 bytes, one commit: <us> us (<us> to <us>)

const SAMPLES int = 50

fn keeper inbox rchan arr byte, out wchan arr byte = {
  use sys.vault
  vault.compartments[0] = vault.Compartment { live = true, account = true }
  for b in "bench" { push vault.compartments[0].label b }
  var secret = arr 32 byte
  for i in 0..32 { secret[i] = byte (100 + i) }
  vault.unlock secret
  assert vault.state == vault.Open
  let opening, waiting = channel bool
  drop opening
  let _ = vault.client 0 inbox out waiting
}

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq

fn report what str, samples view int = {
  for i in 1..samples.len {
    var j = i
    while j > 0 && samples[j - 1] > samples[j] {
      let t = samples[j]
      samples[j] = samples[j - 1]
      samples[j - 1] = t
      j = j - 1
    }
  }
  print "vaultbench: " what ": " (samples[samples.len / 2] / 1000) " us (" (samples[0] / 1000) " to " (samples[samples.len - 1] / 1000) ")\n"
}

fn main = {
  use std.vault
  let freq = cpuHz ()
  let tovault, requests = channel arr byte
  let replies, fromvault = channel arr byte
  let _ = try spawn keeper "vault" requests replies
  var link = vault.link tovault fromvault
  var seed = arr 32 byte
  for i in 0..32 { seed[i] = byte (7 * i + 1) }
  let _ = vault.forget link "signer"
  let _ = vault.forget link "key"
  assert vault.keep link "signer" seed vault.Signs == vault.Ok
  assert vault.keep link "key" seed[0..16] vault.Derives == vault.Ok
  var message = arr 96 byte
  for i in 0..96 { message[i] = byte (2 * i + 1) }
  var value = arr 528 byte
  var samples = arr SAMPLES int
  var check = byte 0
  var info = buffer 32 byte
  for b in "app.playbit.account.signing.v1" { push info b }
  push info 1
  for i in 0..SAMPLES + 1 {
    let t0 = cpuTicks ()
    let prk = std.quic.crypto.hmac "app.playbit.account-key.v1" seed[0..16]
    let derived = std.quic.crypto.hmac prk info
    let signature = sys.vault.sign.signature derived message
    if i > 0 then samples[i - 1] = ns (cpuTicks () - t0) freq
    check = check ^ signature[0]
  }
  report "signature in the caller's cell" samples
  for i in 0..SAMPLES + 1 {
    let t0 = cpuTicks ()
    let signed = vault.sign link "signer" message
    if i > 0 then samples[i - 1] = ns (cpuTicks () - t0) freq
    assert signed.status == vault.Ok && signed.data.len == 64
  }
  report "sign through the vault" samples
  for i in 0..SAMPLES + 1 {
    let t0 = cpuTicks ()
    let derived = vault.derive link "key" message[0..32]
    if i > 0 then samples[i - 1] = ns (cpuTicks () - t0) freq
    assert derived.status == vault.Ok
  }
  report "derive through the vault" samples
  for i in 0..SAMPLES + 1 {
    let t0 = cpuTicks ()
    let absent = vault.get link "nothing"
    if i > 0 then samples[i - 1] = ns (cpuTicks () - t0) freq
    assert absent.status == vault.Absent
  }
  report "get of an absent name" samples
  for i in 0..SAMPLES + 1 {
    value[0] = byte i
    let t0 = cpuTicks ()
    let stored = vault.put link "identity" value
    if i > 0 then samples[i - 1] = ns (cpuTicks () - t0) freq
    assert stored == vault.Ok
  }
  report "put of 528 bytes, one commit" samples
  if check == 255 then print "\n"
  exit 0
}
