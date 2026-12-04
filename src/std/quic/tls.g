-- TLS 1.3 for QUIC v1. Each encryption level transports TLS handshake
-- messages directly in CRYPTO frames (RFC 9001 section 4).
type Secrets = rec handshake arr 32 byte, client arr 32 byte, server arr 32 byte

const X25519MLKEM768 int = 0x11ec

type Ephemeral = rec
  hybrid bool,
  xscalar arr 32 byte,
  pscalar arr 32 byte,
  kem mlkem.Private

type Agreement = rec group int, secret arr 64 byte

fn requireshybrid alpn str -> bool = x509.equal alpn "garden-ap/2" || x509.equal alpn "garden-blob/2" || x509.equal alpn "garden-info/1"

fn derive shared str, hellohash str, psk str -> Secrets = {
  let early = crypto.hmac (arr 32 byte) psk
  let salt = crypto.expand early "derived" (sha256 "") 32
  let hs = crypto.hmac salt shared
  Secrets { hs, crypto.expand hs "c hs traffic" hellohash 32, crypto.expand hs "s hs traffic" hellohash 32 }
}

fn application hs str, finishedhash str -> Secrets = {
  let zero = arr 32 byte
  let salt = crypto.expand hs "derived" (sha256 "") 32
  let master = crypto.hmac salt zero
  Secrets { master, crypto.expand master "c ap traffic" finishedhash 32, crypto.expand master "s ap traffic" finishedhash 32 }
}

fn finished secret str, transcripthash str -> arr 32 byte = {
  let key = crypto.expand secret "finished" "" 32
  crypto.hmac key transcripthash
}

-- Bounded network-order decoding. A negative cursor is sticky.
fn take data str, cursor ref int, width int -> int = {
  let p = copy cursor
  if p < 0 || width < 0 || width > 4 || p > data.len - width then {
    cursor = -1
    return -1
  }
  var v = 0
  for i in 0..width { v = v * 256 + int data[p + i] }
  cursor = p + width
  v
}

fn put out view byte, cursor ref int, width int, value int = {
  let p = copy cursor
  assert p >= 0 && width >= 1 && width <= 4 && p <= out.len - width
  assert value >= 0 && u64 value < u64 1 << u64 (width * 8)
  var v = value
  for i in 0..width {
    out[p + width - i - 1] = byte (v % 256)
    v = v / 256
  }
  cursor = p + width
}

fn append out view byte, cursor ref int, value str = {
  let p = copy cursor
  assert p >= 0 && p <= out.len - value.len
  for i in 0..value.len { out[p + i] = value[i] }
  cursor = p + value.len
}

fn extension out view byte, p ref int, kind int, length int = {
  put out p 2 kind
  put out p 2 length
}

-- RFC 8446 4.2.9: offer only PSK with fresh ephemeral key agreement.
-- pre_shared_key must be last. The binder covers the ClientHello
-- through identities with the final lengths, excluding the binders list.
-- Includes the largest hybrid share, name, transport parameters and ticket.
-- RFC 10024 section 4.1: ML-KEM encapsulation key followed by X25519.
fn hello random str, xshare str, other str, name str, alpn str, transport str, ticket str, age int, psk str, early bool, pqpin bool -> arr byte = {
  let hybrid = requireshybrid alpn
  assert random.len == 32 && xshare.len == 32 && other.len == (if hybrid then 1184 else 65)
  assert name.len > 0 && name.len <= 253 && alpn.len > 0 && alpn.len <= 63 && transport.len <= 512
  assert ticket.len <= 512 && psk.len == 32
  var b = arr 3072 byte
  var p = 4
  put b p 2 0x0303
  append b p random
  put b p 1 0
  put b p 2 2
  put b p 2 0x1301
  put b p 2 0x0100
  let exts = p
  p = p + 2
  extension b p 0 (name.len + 5)
  put b p 2 (name.len + 3)
  put b p 1 0
  put b p 2 name.len
  append b p name
  if hybrid then {
    extension b p 10 4
    put b p 2 2
    put b p 2 X25519MLKEM768
  } else {
    extension b p 10 6
    put b p 2 4
    put b p 2 29
    put b p 2 23
  }
  if pqpin then {
    extension b p 13 4
    put b p 2 2
    put b p 2 (int x509.MLDSA65)
  } else {
    extension b p 13 6
    put b p 2 4
    put b p 2 (int x509.ECDSA)
    put b p 2 (int x509.ED25519)
  }
  extension b p 16 (alpn.len + 3)
  put b p 2 (alpn.len + 1)
  put b p 1 alpn.len
  append b p alpn
  extension b p 43 3
  put b p 1 2
  put b p 2 0x0304
  if hybrid then {
    extension b p 51 1222
    put b p 2 1220
    put b p 2 X25519MLKEM768
    put b p 2 1216
    append b p other
    append b p xshare
  } else {
    extension b p 51 107
    put b p 2 105
    put b p 2 29
    put b p 2 32
    append b p xshare
    put b p 2 23
    put b p 2 65
    append b p other
  }
  extension b p 57 transport.len
  append b p transport
  extension b p 45 2
  put b p 2 0x0101
  var binder = 0
  if ticket.len > 0 then {
    if early then extension b p 42 0
    extension b p 41 (43 + ticket.len)
    put b p 2 (6 + ticket.len)
    put b p 2 ticket.len
    append b p ticket
    put b p 4 age
    binder = p
    put b p 2 33
    put b p 1 32
    p = p + 32
  }
  var fix = exts
  put b fix 2 (p - exts - 2)
  fix = 0
  put b fix 1 1
  put b fix 3 (p - 4)
  if binder != 0 then {
    let secret = crypto.hmac (arr 32 byte) psk
    let key = crypto.expand secret "res binder" (sha256 "") 32
    let mac = finished key (sha256 b[0..binder])
    for i in 0..32 { b[binder + 3 + i] = mac[i] }
  }
  copy b[0..p]
}

-- RFC 8446 section 4.1.3. Reject unknown, duplicate and unsolicited
-- extensions, HelloRetryRequest, downgrade or a different key share.
-- The HelloRetryRequest random from RFC 8446 section 4.1.3.
-- RFC 10024 sections 4.2-4.3: ciphertext || X25519 share on the
-- wire, ML-KEM secret || X25519 secret into the TLS key schedule.
fn serverhello body str, keys ref Ephemeral, offered bool, resumed ref bool, alert ref int -> opt Agreement = {
  resumed = false
  alert = 50
  if body.len < 40 then return None
  alert = 47
  var p = 0
  if take body p 2 != 0x0303 then return None
  var r = 2
  if take body r 4 == 0xcf21ad74 && take body r 4 == 0xe59a6111 && take body r 4 == 0xbe1d8c02 && take body r 4 == 0x1e65b891 && take body r 4 == 0xc2a21116 && take body r 4 == 0x7abb8c5e && take body r 4 == 0x079e09e2 && take body r 4 == 0xc8a8339c then return None
  p = 34
  if take body p 1 != 0 || take body p 2 != 0x1301 || take body p 1 != 0 then return None
  alert = 50
  let extlen = take body p 2
  if p < 0 || extlen != body.len - p then return None
  var version = false
  var selected = 0
  var key = arr 64 byte
  while p < body.len {
    alert = 50
    let kind = take body p 2
    let n = take body p 2
    if p < 0 || n > body.len - p then return None
    if kind == 43 then {
      if n != 2 then return None
      alert = 47
      if version then return None
      if take body p 2 != 0x0304 then return None
      version = true
    } else if kind == 51 then {
      if n < 4 then return None
      let group = take body p 2
      let width = take body p 2
      if width != n - 4 then return None
      alert = 47
      if selected != 0 then return None
      if keys.hybrid then {
        if group != X25519MLKEM768 || width != 1120 then return None
        if !x25519.agree keys.xscalar body[p + 1088..p + width] key[32..64] then return None
        if !mlkem.decapsulate keys.kem body[p..p + 1088] key[0..32] then {
          alert = 80
          return None
        }
      } else if group == 29 && width == 32 then {
        if !x25519.agree keys.xscalar body[p..p + width] key[0..32] then return None
      } else if group == 23 && width == 65 then {
        if !p256dh.agree keys.pscalar body[p..p + width] key[0..32] then return None
      } else return None
      p = p + width
      selected = group
    } else if kind == 41 && offered then {
      if n != 2 then return None
      alert = 47
      if copy resumed || take body p 2 != 0 then return None
      resumed = true
    } else {
      alert = 110
      return None
    }
  }
  if selected == 0 || !version then {
    alert = 109
    return None
  }
  alert = 0
  Some Agreement { selected, key }
}
