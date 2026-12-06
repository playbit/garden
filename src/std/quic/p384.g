-- NIST P-384 signature verification with SHA-384 (FIPS 186-5 6.4.2,
-- SEC 2 2.5.1). It follows p256.g with twelve little-endian limbs.
-- Curve constants are in Montgomery form, as there.
type Num = rec d arr 12 u32

type Mod = rec p Num, rr Num, inverse u32
type Point = rec x Num, y Num, z Num
type Affine = rec x Num, y Num

fn one -> Num = {
  var x = Num { }
  x.d[0] = 1
  x
}

fn compare a Num, b Num -> int = {
  for j in 0..12 {
    let i = 11 - j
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
  for i in 0..12 {
    let v = 0x100000000 + u64 a.d[i] - u64 b.d[i] - borrow
    borrow = 1 - (v >> 32)
    x.d[i] = u32 (v & 0xffffffff)
  }
  x, u32 borrow
}

fn subtract a Num, b Num -> Num = {
  let d, _ = difference a b
  d
}

fn choose a Num, b Num, takeb u32 -> Num = {
  let mask = takeb * 0xffffffff
  var out = Num { }
  for i in 0..12 { out.d[i] = a.d[i] ^ (a.d[i] ^ b.d[i]) & mask }
  out
}

fn nonzero n Num -> u32 = {
  var bits = u32 0
  for i in 0..12 { bits = bits | n.d[i] }
  u32 (u64 bits + 0xffffffff >> 32)
}

fn reduced n Num, carry u32, m ref Mod -> Num = {
  let d, borrow = difference n m.p
  choose n d (carry | 1 - borrow)
}

fn plus a Num, b Num, m ref Mod -> Num = {
  var x = Num { }
  var c = u64 0
  for i in 0..12 {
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
  for i in 0..12 {
    let z = u64 d.d[i] + u64 (m.p.d[i] & mask) + c
    out.d[i] = u32 (z & 0xffffffff)
    c = z >> 32
  }
  out
}

-- Montgomery reduction in radix 2^32. A limb product plus an existing
-- limb and a carry fits u64. m.inverse is -m.p[0]^-1 modulo 2^32.
fn mult a Num, b Num, m ref Mod -> Num = {
  var t = arr 25 u32
  for i in 0..12 {
    var c = u64 0
    for j in 0..12 {
      let z = u64 a.d[i] * u64 b.d[j] + u64 t[i + j] + c
      t[i + j] = u32 (z & 0xffffffff)
      c = z >> 32
    }
    t[i + 12] = u32 c
  }
  for i in 0..12 {
    let f = u64 t[i] * u64 m.inverse & 0xffffffff
    var c = u64 0
    for j in 0..12 {
      let z = f * u64 m.p.d[j] + u64 t[i + j] + c
      t[i + j] = u32 (z & 0xffffffff)
      c = z >> 32
    }
    for k in i + 12..25 {
      let z = u64 t[k] + c
      t[k] = u32 (z & 0xffffffff)
      c = z >> 32
    }
  }
  var out = Num { }
  for i in 0..12 { out.d[i] = t[12 + i] }
  reduced out t[24] m
}

fn bit n Num, i int -> bool = n.d[i / 32] & 1 << u32 (i % 32) != 0

fn inverse x Num, m ref Mod -> Num = {
  var two = Num { }
  two.d[0] = 2
  let e = subtract m.p two
  var r = mult (one ()) m.rr m
  for i in 0..384 {
    r = mult r r m
    if bit e (383 - i) then r = mult r x m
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
  if s.len < 1 || s.len > 49 || s[0] >= 128 then return None
  if s[0] == 0 && (s.len < 2 || s[1] < 128) then return None
  if s.len == 49 && s[0] != 0 then return None
  if s[0] == 0 then return Some (frombytes s[1..s.len])
  Some (frombytes s)
}

-- Both integers fit one length octet, so the sequence is at most 104 bytes.
fn verify public str, message str, signature str -> bool = {
  if public.len != 97 || public[0] != 4 then return false
  if signature.len < 8 || signature.len > 104 || signature[0] != 48 || int signature[1] != signature.len - 2 || signature[2] != 2 then return false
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
  if public.len != 97 || public[0] != 4 then return None
  let px = frombytes public[1..49]
  let py = frombytes public[49..97]
  if compare px f.p >= 0 || compare py f.p >= 0 then return None
  let q = Affine { x = mult px f.rr f, y = mult py f.rr f }
  let lhs = mult q.y q.y f
  let cube = mult q.x (mult q.x q.x f) f
  let rhs = plus (minus cube (plus q.x (plus q.x q.x f) f) f) (curveb ()) f
  if compare lhs rhs != 0 then return None
  Some q
}

-- The 384-bit digest is as wide as the order, so it is used whole.
fn checksignature q Affine, message str, r Num, s Num, f ref Mod, n ref Mod -> bool = {
  let digest = sha512.sha384 message
  var z = frombytes digest
  if compare z n.p >= 0 then z = subtract z n.p
  let w = inverse (mult s n.rr n) n
  let u = mult z w n
  let v = mult r w n
  let g = Affine { x = gx (), y = gy () }
  let unit = mult (one ()) f.rr f
  var sum = Point { }
  for step in 0..384 {
    let i = 383 - step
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
  m.p.d[1] = 0x0
  m.p.d[2] = 0x0
  m.p.d[3] = 0xffffffff
  m.p.d[4] = 0xfffffffe
  m.p.d[5] = 0xffffffff
  m.p.d[6] = 0xffffffff
  m.p.d[7] = 0xffffffff
  m.p.d[8] = 0xffffffff
  m.p.d[9] = 0xffffffff
  m.p.d[10] = 0xffffffff
  m.p.d[11] = 0xffffffff
  m.rr.d[0] = 0x1
  m.rr.d[1] = 0xfffffffe
  m.rr.d[2] = 0x0
  m.rr.d[3] = 0x2
  m.rr.d[4] = 0x0
  m.rr.d[5] = 0xfffffffe
  m.rr.d[6] = 0x0
  m.rr.d[7] = 0x2
  m.rr.d[8] = 0x1
  m.rr.d[9] = 0x0
  m.rr.d[10] = 0x0
  m.rr.d[11] = 0x0
  m.inverse = 0x1
  m
}

fn order -> Mod = {
  var m = Mod { }
  m.p.d[0] = 0xccc52973
  m.p.d[1] = 0xecec196a
  m.p.d[2] = 0x48b0a77a
  m.p.d[3] = 0x581a0db2
  m.p.d[4] = 0xf4372ddf
  m.p.d[5] = 0xc7634d81
  m.p.d[6] = 0xffffffff
  m.p.d[7] = 0xffffffff
  m.p.d[8] = 0xffffffff
  m.p.d[9] = 0xffffffff
  m.p.d[10] = 0xffffffff
  m.p.d[11] = 0xffffffff
  m.rr.d[0] = 0x19b409a9
  m.rr.d[1] = 0x2d319b24
  m.rr.d[2] = 0xdf1aa419
  m.rr.d[3] = 0xff3d81e5
  m.rr.d[4] = 0xfcb82947
  m.rr.d[5] = 0xbc3e483a
  m.rr.d[6] = 0x4aab1cc5
  m.rr.d[7] = 0xd40d4917
  m.rr.d[8] = 0x28266895
  m.rr.d[9] = 0x3fb05b7a
  m.rr.d[10] = 0x2b39bf21
  m.rr.d[11] = 0xc84ee01
  m.inverse = 0xe88fdc45
  m
}

fn curveb -> Num = {
  var n = Num { }
  n.d[0] = 0x9d412dcc
  n.d[1] = 0x8118871
  n.d[2] = 0x7a4c32ec
  n.d[3] = 0xf729add8
  n.d[4] = 0x1920022e
  n.d[5] = 0x77f2209b
  n.d[6] = 0x94938ae2
  n.d[7] = 0xe3374bee
  n.d[8] = 0x1f022094
  n.d[9] = 0xb62b21f4
  n.d[10] = 0x604fbff9
  n.d[11] = 0xcd08114b
  n
}

fn gx -> Num = {
  var n = Num { }
  n.d[0] = 0x49c0b528
  n.d[1] = 0x3dd07566
  n.d[2] = 0xa0d6ce38
  n.d[3] = 0x20e378e2
  n.d[4] = 0x541b4d6e
  n.d[5] = 0x879c3afc
  n.d[6] = 0x59a30eff
  n.d[7] = 0x64548684
  n.d[8] = 0x614ede2b
  n.d[9] = 0x812ff723
  n.d[10] = 0x299e1513
  n.d[11] = 0x4d3aadc2
  n
}

fn gy -> Num = {
  var n = Num { }
  n.d[0] = 0x4b03a4fe
  n.d[1] = 0x23043dad
  n.d[2] = 0x7bb4a9ac
  n.d[3] = 0xa1bfa8bf
  n.d[4] = 0x2e83b050
  n.d[5] = 0x8bade756
  n.d[6] = 0x68f4ffd9
  n.d[7] = 0xc6c35219
  n.d[8] = 0x3969a840
  n.d[9] = 0xdd800226
  n.d[10] = 0x5a15c5e9
  n.d[11] = 0x2b78abc2
  n
}
