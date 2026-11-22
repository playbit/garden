-- PureEdDSA verification (RFC 8032 sections 5.1.3 through 5.1.7).
-- Extended Edwards coordinates satisfy X*Y = Z*T, with x=X/Z, y=Y/Z.
type Point = rec
  x x25519.Fe,
  y x25519.Fe,
  z x25519.Fe,
  t x25519.Fe

fn words a u64, b u64, c u64, d u64 -> x25519.Fe = {
  var out = x25519.Fe { }
  for i in 0..4 {
    let shift = u64 (i * 16)
    out.limb[i] = a >> shift & 65535
    out.limb[i + 4] = b >> shift & 65535
    out.limb[i + 8] = c >> shift & 65535
    out.limb[i + 12] = d >> shift & 65535
  }
  out
}

global curve x25519.Fe = words 0x75eb4dca135978a3 0x00700a4d4141d8ab 0x8cc740797779e898 0x52036cee2b6ffe73
global sqrtm1 x25519.Fe = words 0xc4ee1b274a0ea0b0 0x2f431806ad2fe478 0x2b4d00993dfbd7a7 0x2b8324804fc1df0b
global base Point = basepoint ()
global order arr 32 byte = grouporder ()

fn grouporder -> arr 32 byte = {
  var l = arr 32 byte
  store l 0 (u64 0x5812631a5cf5d3ed)
  store l 8 (u64 0x14def9dea2f79cd6)
  store l 24 (u64 0x1000000000000000)
  l
}

fn basepoint -> Point = {
  var p = Point { }
  p.x = words 0xc9562d608f25d51a 0x692cc7609525a7b2 0xc0a4e231fdd6dc5c 0x216936d3cd6e53fe
  p.y = words 0x6666666666666658 0x6666666666666666 0x6666666666666666 0x6666666666666666
  p.z.limb[0] = 1
  p.t = x25519.multiply p.x p.y
  p
}

fn identity -> Point = {
  var p = Point { }
  p.y.limb[0] = 1
  p.z.limb[0] = 1
  p
}

fn equal a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn same a ref x25519.Fe, b ref x25519.Fe -> bool = {
  let x = x25519.pack a
  let y = x25519.pack b
  equal x y
}

-- Canonical point decoding. Recover x from y, reject a non-square or
-- negative zero, and choose the root with the encoded parity.
-- Raise u/v to (p+3)/8 = 2^252 - 2.
fn point bytes str, out ref Point -> bool = {
  if bytes.len != 32 then return false
  var encoded = arr 32 byte
  for i in 0..32 { encoded[i] = bytes[i] }
  let sign = encoded[31] >> 7
  encoded[31] = encoded[31] & 127
  var p = identity ()
  for i in 0..16 { p.y.limb[i] = u64 encoded[2 * i] | u64 encoded[2 * i + 1] << 8 }
  if !equal (x25519.pack p.y) encoded then return false
  var y2 = x25519.multiply p.y p.y
  var u = x25519.subtract y2 p.z
  var dy2 = x25519.multiply curve y2
  var v = x25519.add dy2 p.z
  var inv = x25519.inverse v
  var ratio = x25519.multiply u inv
  var r = ratio
  for i in 0..250 {
    var r2 = x25519.multiply r r
    r = x25519.multiply r2 ratio
  }
  p.x = x25519.multiply r r
  var x2 = x25519.multiply p.x p.x
  var vx2 = x25519.multiply v x2
  if !same vx2 u then {
    p.x = x25519.multiply p.x sqrtm1
    x2 = x25519.multiply p.x p.x
    vx2 = x25519.multiply v x2
    if !same vx2 u then return false
  }
  let xbytes = x25519.pack p.x
  if xbytes[0] & 1 != sign then {
    var zero = x25519.Fe { }
    if same p.x zero then return false
    p.x = x25519.subtract zero p.x
  }
  p.t = x25519.multiply p.x p.y
  out = p
  true
}

fn sum p ref Point, q ref Point -> Point = {
  var yp = x25519.subtract p.y p.x
  var yq = x25519.subtract q.y q.x
  var a = x25519.multiply yp yq
  yp = x25519.add p.y p.x
  yq = x25519.add q.y q.x
  var b = x25519.multiply yp yq
  var tt = x25519.multiply p.t q.t
  var dt = x25519.multiply curve tt
  var c = x25519.add dt dt
  var zz = x25519.multiply p.z q.z
  var d = x25519.add zz zz
  var e = x25519.subtract b a
  var f = x25519.subtract d c
  var g = x25519.add d c
  var h = x25519.add b a
  Point { x25519.multiply e f, x25519.multiply g h, x25519.multiply f g, x25519.multiply e h }
}

-- Only public scalars (signature, challenge and group order) use this.
fn times p ref Point, scalar str -> Point = {
  var q = identity ()
  for i in 0..scalar.len * 8 {
    let bit = scalar.len * 8 - 1 - i
    q = sum q q
    if scalar[bit / 8] >> byte (bit % 8) & 1 != 0 then q = sum q p
  }
  q
}

fn equivalent a ref Point, b ref Point -> bool = {
  var x = x25519.multiply a.x b.z
  var y = x25519.multiply b.x a.z
  if !same x y then return false
  x = x25519.multiply a.y b.z
  y = x25519.multiply b.y a.z
  same x y
}

fn scalarok scalar str -> bool = {
  for i in 0..32 {
    let j = 31 - i
    if scalar[j] != order[j] then return scalar[j] < order[j]
  }
  false
}

-- A TLS Ed25519 key must identify a non-identity prime-order point.
-- Check the uncofactored equation [S]B = R + [H(R,A,M)]A exactly.
fn verify public str, message str, signature str -> bool = {
  if public.len != 32 || signature.len != 64 then return false
  let rbytes = signature[0..32]
  let s = signature[32..64]
  if !scalarok s then return false
  var a = Point { }
  var r = Point { }
  if !point public a || !point rbytes r then return false
  var id = identity ()
  if equivalent a id then return false
  var subgroup = times a order
  if !equivalent subgroup id then return false
  var hash = sha512.start ()
  sha512.update hash rbytes
  sha512.update hash public
  sha512.update hash message
  let challenge = sha512.finish hash
  var lhs = times base s
  var ka = times a challenge
  var rhs = sum r ka
  equivalent lhs rhs
}
