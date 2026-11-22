-- NIST P-256 signature verification (FIPS 186-5). The arithmetic here
-- uses little-endian limbs. Field operations also serve ECDH; their
-- control flow and memory addresses are independent of their operands.
type Num = rec d arr 8 u32

type Mod = rec p Num, rr Num, inverse u32
type Point = rec x Num, y Num, z Num
type Affine = rec x Num, y Num

fn one -> Num = {
  var x = Num { }
  x.d[0] = 1
  x
}

fn compare a Num, b Num -> int = {
  for j in 0..8 {
    let i = 7 - j
    if a.d[i] < b.d[i] then return -1
    if a.d[i] > b.d[i] then return 1
  }
  0
}

fn frombytes s str -> Num = {
  var n = Num { }
  for i in 0..s.len {
    let pos = s.len - 1 - i
    n.d[pos / 4] = n.d[pos / 4] | u32 s[i] << u32 (pos % 4 * 8)
  }
  n
}

fn difference a Num, b Num -> Num, u32 = {
  var x = Num { }
  var borrow = u64 0
  for i in 0..8 {
    let v = 0x100000000 + u64 a.d[i] - u64 b.d[i] - borrow
    borrow = 1 - (v >> 32)
    x.d[i] = u32 (v & 0xffffffff)
  }
  x, u32 borrow
}

fn subtract a Num, b Num -> Num = {
  let d, borrow = difference a b
  d
}

fn choose a Num, b Num, takeb u32 -> Num = {
  let mask = takeb * 0xffffffff
  var out = Num { }
  for i in 0..8 { out.d[i] = a.d[i] ^ (a.d[i] ^ b.d[i]) & mask }
  out
}

fn nonzero n Num -> u32 = {
  var bits = u32 0
  for i in 0..8 { bits = bits | n.d[i] }
  u32 (u64 bits + 0xffffffff >> 32)
}

fn reduced n Num, carry u32, m ref Mod -> Num = {
  let d, borrow = difference n m.p
  choose n d (carry | 1 - borrow)
}

fn plus a Num, b Num, m ref Mod -> Num = {
  var x = Num { }
  var c = u64 0
  for i in 0..8 {
    let z = u64 a.d[i] + u64 b.d[i] + c
    x.d[i] = u32 (z & 0xffffffff)
    c = z >> 32
  }
  reduced x (u32 c) m
}

fn minus a Num, b Num, m ref Mod -> Num = {
  let d, borrow = difference a b
  let mask = borrow * 0xffffffff
  var out = Num { }
  var c = u64 0
  for i in 0..8 {
    let z = u64 d.d[i] + u64 (m.p.d[i] & mask) + c
    out.d[i] = u32 (z & 0xffffffff)
    c = z >> 32
  }
  out
}

-- Montgomery reduction in radix 2^32. A limb product plus an existing
-- limb and a carry fits u64. m.inverse is -m.p[0]^-1 modulo 2^32.
fn mult a Num, b Num, m ref Mod -> Num = {
  var t = arr 17 u32
  for i in 0..8 {
    var c = u64 0
    for j in 0..8 {
      let z = u64 a.d[i] * u64 b.d[j] + u64 t[i + j] + c
      t[i + j] = u32 (z & 0xffffffff)
      c = z >> 32
    }
    t[i + 8] = u32 c
  }
  for i in 0..8 {
    let f = u64 t[i] * u64 m.inverse & 0xffffffff
    var c = u64 0
    for j in 0..8 {
      let z = f * u64 m.p.d[j] + u64 t[i + j] + c
      t[i + j] = u32 (z & 0xffffffff)
      c = z >> 32
    }
    for k in i + 8..17 {
      let z = u64 t[k] + c
      t[k] = u32 (z & 0xffffffff)
      c = z >> 32
    }
  }
  var out = Num { }
  for i in 0..8 { out.d[i] = t[8 + i] }
  reduced out t[16] m
}

fn bit n Num, i int -> bool = n.d[i / 32] & 1 << u32 (i % 32) != 0

fn inverse x Num, m ref Mod -> Num = {
  var two = Num { }
  two.d[0] = 2
  let e = subtract m.p two
  var r = mult (one ()) m.rr m
  for i in 0..256 {
    r = mult r r m
    if bit e (255 - i) then r = mult r x m
  }
  r
}

-- dbl-2001-b and Jacobian mixed addition with explicit infinity handling.
fn twice q Point, m ref Mod -> Point = {
  let zz = mult q.z q.z m
  let yy = mult q.y q.y m
  let beta = mult q.x yy m
  let term = mult (minus q.x zz m) (plus q.x zz m) m
  let alpha = plus (plus term term m) term m
  let b2 = plus beta beta m
  let b4 = plus b2 b2 m
  let x = minus (mult alpha alpha m) (plus b4 b4 m) m
  let yz = plus q.y q.z m
  let z = minus (minus (mult yz yz m) yy m) zz m
  let gamma = mult yy yy m
  let g2 = plus gamma gamma m
  let g4 = plus g2 g2 m
  let y = minus (mult alpha (minus b4 x m) m) (plus g4 g4 m) m
  Point { x = x, y = y, z = z }
}

fn selectpoint a Point, b Point, bit u32 -> Point = Point { x = choose a.x b.x bit, y = choose a.y b.y bit, z = choose a.z b.z bit }

-- h == 0, r != 0 gives infinity (Z=0) in the formula above.
fn add q Point, b Affine, one Num, m ref Mod -> Point = {
  let zz = mult q.z q.z m
  let h = minus (mult b.x zz m) q.x m
  let r = minus (mult (mult b.y zz m) q.z m) q.y m
  let hh = mult h h m
  let hhh = mult h hh m
  let v = mult q.x hh m
  let x = minus (minus (mult r r m) hhh m) (plus v v m) m
  let y = minus (mult r (minus v x m) m) (mult q.y hhh m) m
  let sum = Point { x = x, y = y, z = mult q.z h m }
  let bothzero = 1 - nonzero h & 1 - nonzero r
  let finite = selectpoint sum (twice q m) bothzero
  selectpoint finite Point { x = b.x, y = b.y, z = one } (1 - nonzero q.z)
}

-- Signature integer content from the canonical ASN.1 sequence.
fn scalar s str -> opt Num = {
  if s.len < 1 || s.len > 33 || s[0] >= 128 then return None
  if s[0] == 0 && (s.len < 2 || s[1] < 128) then return None
  if s.len == 33 && s[0] != 0 then return None
  if s[0] == 0 then return Some (frombytes s[1..s.len])
  Some (frombytes s)
}

fn verify public str, message str, signature str -> bool = {
  if public.len != 65 || public[0] != 4 then return false
  if signature.len < 8 || signature.len > 72 || signature[0] != 48 || int signature[1] != signature.len - 2 || signature[2] != 2 then return false
  let pos = 4 + int signature[3]
  if pos + 2 >= signature.len || signature[pos] != 2 || int signature[pos + 1] != signature.len - pos - 2 then return false
  if let r = scalar signature[4..pos] then if let s = scalar signature[pos + 2..signature.len] then return valid public message r s
  false
}

fn valid public str, message str, r Num, s Num -> bool = {
  var f = field ()
  var n = order ()
  if compare r n.p >= 0 || compare s n.p >= 0 then return false
  if let q = decodepoint public f then return checksignature q message r s f n
  false
}

fn decodepoint public str, f ref Mod -> opt Affine = {
  if public.len != 65 || public[0] != 4 then return None
  let px = frombytes public[1..33]
  let py = frombytes public[33..65]
  if compare px f.p >= 0 || compare py f.p >= 0 then return None
  let q = Affine { x = mult px f.rr f, y = mult py f.rr f }
  let lhs = mult q.y q.y f
  let cube = mult q.x (mult q.x q.x f) f
  let rhs = plus (minus cube (plus q.x (plus q.x q.x f) f) f) (curveb ()) f
  if compare lhs rhs != 0 then return None
  Some q
}

fn checksignature q Affine, message str, r Num, s Num, f ref Mod, n ref Mod -> bool = {
  let digest = sha256 message
  var z = frombytes digest
  if compare z n.p >= 0 then z = subtract z n.p
  let w = inverse (mult s n.rr n) n
  let u = mult z w n
  let v = mult r w n
  let g = Affine { x = gx (), y = gy () }
  let unit = mult (one ()) f.rr f
  var sum = Point { }
  for step in 0..256 {
    let i = 255 - step
    sum = twice sum f
    if bit u i then sum = add sum g unit f
    if bit v i then sum = add sum q unit f
  }
  if compare sum.z Num { } == 0 then return false
  let inv = inverse sum.z f
  var x = mult (mult sum.x (mult inv inv f) f) (one ()) f
  if compare x n.p >= 0 then x = subtract x n.p
  compare x r == 0
}

fn field -> Mod = {
  var m = Mod { }
  m.p.d[0] = 0xffffffff
  m.p.d[1] = 0xffffffff
  m.p.d[2] = 0xffffffff
  m.p.d[3] = 0x0
  m.p.d[4] = 0x0
  m.p.d[5] = 0x0
  m.p.d[6] = 0x1
  m.p.d[7] = 0xffffffff
  m.rr.d[0] = 0x3
  m.rr.d[1] = 0x0
  m.rr.d[2] = 0xffffffff
  m.rr.d[3] = 0xfffffffb
  m.rr.d[4] = 0xfffffffe
  m.rr.d[5] = 0xffffffff
  m.rr.d[6] = 0xfffffffd
  m.rr.d[7] = 0x4
  m.inverse = 0x1
  m
}

fn order -> Mod = {
  var m = Mod { }
  m.p.d[0] = 0xfc632551
  m.p.d[1] = 0xf3b9cac2
  m.p.d[2] = 0xa7179e84
  m.p.d[3] = 0xbce6faad
  m.p.d[4] = 0xffffffff
  m.p.d[5] = 0xffffffff
  m.p.d[6] = 0x0
  m.p.d[7] = 0xffffffff
  m.rr.d[0] = 0xbe79eea2
  m.rr.d[1] = 0x83244c95
  m.rr.d[2] = 0x49bd6fa6
  m.rr.d[3] = 0x4699799c
  m.rr.d[4] = 0x2b6bec59
  m.rr.d[5] = 0x2845b239
  m.rr.d[6] = 0xf3d95620
  m.rr.d[7] = 0x66e12d94
  m.inverse = 0xee00bc4f
  m
}

fn curveb -> Num = {
  var n = Num { }
  n.d[0] = 0x29c4bddf
  n.d[1] = 0xd89cdf62
  n.d[2] = 0x78843090
  n.d[3] = 0xacf005cd
  n.d[4] = 0xf7212ed6
  n.d[5] = 0xe5a220ab
  n.d[6] = 0x4874834
  n.d[7] = 0xdc30061d
  n
}

fn gx -> Num = {
  var n = Num { }
  n.d[0] = 0x18a9143c
  n.d[1] = 0x79e730d4
  n.d[2] = 0x5fedb601
  n.d[3] = 0x75ba95fc
  n.d[4] = 0x77622510
  n.d[5] = 0x79fb732b
  n.d[6] = 0xa53755c6
  n.d[7] = 0x18905f76
  n
}

fn gy -> Num = {
  var n = Num { }
  n.d[0] = 0xce95560a
  n.d[1] = 0xddf25357
  n.d[2] = 0xba19e45c
  n.d[3] = 0x8b4ab8e4
  n.d[4] = 0xdd21f325
  n.d[5] = 0xd2e88688
  n.d[6] = 0x25885d85
  n.d[7] = 0x8571ff18
  n
}
