-- Envelope v1: RFC 9180 base mode, draft-ietf-hpke-pq-05
-- MLKEM768-X25519 (draft-connolly-cfrg-xwing-kem-11), HKDF-SHA256,
-- AES-256-GCM. One fresh encapsulation protects one 32-byte secret: an epoch's in
-- a filesystem, or one end's in a handshake (std.pair).
const VERSION byte = 1

const EPOCH_SECRET byte = 1
const ENROLL_NONCE byte = 2

type Context = rec
  filesystem arr 16 byte,
  epoch arr 32 byte,
  recipient arr 32 byte,
  usage byte

-- Same canonical bytes for the HPKE setup info and AEAD associated data.
-- Fixed field widths and the terminal zero in the domain are part of v1.
fn binding context ref Context -> buffer 103 byte = {
  var data = buffer 103 byte
  for b in "garden.fs.epoch.wrap\0" { push data b }
  push data VERSION
  for b in context.filesystem { push data b }
  for b in context.epoch { push data b }
  for b in context.recipient { push data b }
  push data context.usage
  data
}

-- HPKE-v1 || "HPKE" || kem_id || kdf_id || aead_id. IDs are big-endian.
fn label out view byte, cursor ref int, what str = {
  use quic.tls
  tls.append out cursor "HPKE-v1HPKE"
  tls.put out cursor 2 0x647a
  tls.put out cursor 2 1
  tls.put out cursor 2 2
  tls.append out cursor what
}

fn extract salt str, what str, input str -> arr 32 byte = {
  var message = arr 144 byte
  var pos = 0
  label message pos what
  quic.tls.append message pos input
  quic.crypto.hmac salt message[0..pos]
}

fn expand secret str, what str, context str, length int -> arr 32 byte = {
  var message = arr 128 byte
  var pos = 0
  quic.tls.put message pos 2 length
  label message pos what
  quic.tls.append message pos context
  quic.tls.put message pos 1 1
  quic.crypto.hmac secret message[0..pos]
}

type Cipher = rec rounds arr 240 byte, nonce arr 12 byte

-- RFC 9180 section 5.1. Base mode has empty psk and psk_id. The record
-- sequence number is always zero. Neither the context nor nonce is reused.
fn cipher shared str, info str -> Cipher = {
  var context = arr 65 byte
  let pskid = extract "" "psk_id_hash" ""
  let infohash = extract "" "info_hash" info
  store context 1 pskid
  store context 33 infohash
  let secret = extract shared "secret" ""
  let key = expand secret "key" context 32
  let nonce = expand secret "base_nonce" context 12
  var out = Cipher { }
  out.rounds = ap.crypto.schedule key
  blit out.nonce nonce[0..12]
  out
}

fn xpublic scalar str, out view byte -> bool = {
  var base = arr 32 byte
  base[0] = 9
  quic.x25519.agree scalar base out
}

-- The vault retains the 32-byte X-Wing private seed. ExpandDecapsulationKey
-- derives both private components. The public encoding is ek_M || pk_X.
scrub fn publickey seed str, out view byte -> bool = {
  if seed.len != 32 || out.len != 1216 then return false
  var expanded = arr 96 byte
  keccak.shake256 seed expanded
  var key = mlkem.Private { }
  mlkem.generate expanded[0..64] key out[0..1184] && xpublic expanded[64..96] out[1184..1216]
}

-- X-Wing section 5.3 (the last six bytes are the X-Wing label).
fn combine mlsecret str, xsecret str, xenc str, xrecipient str -> arr 32 byte = {
  use quic.tls
  var input = arr 134 byte
  var pos = 0
  tls.append input pos mlsecret
  tls.append input pos xsecret
  tls.append input pos xenc
  tls.append input pos xrecipient
  tls.append input pos "\\.//^\\"
  keccak.sha3_256 input
}

-- On success: version || enc_M || enc_X || AEAD(epoch secret). The caller
-- authenticates the recipient key against the signed roster and obtains
-- 64 fresh random bytes from the vault for each call.
fn seal recipientkey str, context ref Context, coins str, secret str, out view byte -> bool = {
  context.usage == EPOCH_SECRET && sealbound recipientkey context coins secret out
}

fn sealchallenge recipientkey str, context ref Context, coins str, nonce str, out view byte -> bool = {
  context.usage == ENROLL_NONCE && sealbound recipientkey context coins nonce out
}

scrub fn sealbound recipientkey str, context ref Context, coins str, secret str, out view byte -> bool = {
  let info = binding context
  sealinfo recipientkey info coins secret out
}

-- Info says what the envelope is for, in at most 118 bytes (extract). It starts
-- with a domain of its own, so an envelope for one purpose never opens as another.
scrub fn sealinfo recipientkey str, info str, coins str, secret str, out view byte -> bool = {
  if recipientkey.len != 1216 || coins.len != 64 || secret.len != 32 || out.len != 1169 then return false
  var xsecret = arr 32 byte
  var xenc = arr 32 byte
  if !quic.x25519.agree coins[32..64] recipientkey[1184..1216] xsecret then return false
  if !xpublic coins[32..64] xenc then return false
  var mlsecret = arr 32 byte
  if !mlkem.encapsulate recipientkey[0..1184] coins[0..32] out[1..1089] mlsecret then return false
  let shared = combine mlsecret xsecret xenc recipientkey[1184..1216]
  let keys = cipher shared info
  var body = arr 48 byte
  blit body[0..32] secret
  if !quic.crypto.gcmseal keys.rounds keys.nonce 0 info body then return false
  out[0] = VERSION
  blit out[1089..1121] xenc
  blit out[1121..1169] body
  true
}

-- Open into a private vault buffer. The caller checks the signed epoch
-- commitment before installing the secret. All failures preserve out.
fn open seed str, context ref Context, wrapped str, out view byte -> bool = {
  context.usage == EPOCH_SECRET && openbound seed context wrapped out
}

fn openchallenge seed str, context ref Context, wrapped str, out view byte -> bool = {
  context.usage == ENROLL_NONCE && openbound seed context wrapped out
}

scrub fn openbound seed str, context ref Context, wrapped str, out view byte -> bool = {
  let info = binding context
  openinfo seed info wrapped out
}

scrub fn openinfo seed str, info str, wrapped str, out view byte -> bool = {
  if seed.len != 32 || wrapped.len != 1169 || out.len != 32 then return false
  if wrapped[0] != VERSION then return false
  var expanded = arr 96 byte
  keccak.shake256 seed expanded
  var xsecret = arr 32 byte
  var xrecipient = arr 32 byte
  if !quic.x25519.agree expanded[64..96] wrapped[1089..1121] xsecret then return false
  if !xpublic expanded[64..96] xrecipient then return false
  var key = mlkem.Private { }
  var ek = arr 1184 byte
  if !mlkem.generate expanded[0..64] key ek then return false
  var mlsecret = arr 32 byte
  if !mlkem.decapsulate key wrapped[1..1089] mlsecret then return false
  let shared = combine mlsecret xsecret wrapped[1089..1121] xrecipient
  let keys = cipher shared info
  var body = arr 48 byte
  blit body wrapped[1121..1169]
  if !quic.crypto.gcmopen keys.rounds keys.nonce 0 info body then return false
  blit out body[0..32]
  true
}
