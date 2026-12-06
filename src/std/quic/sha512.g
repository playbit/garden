-- FIPS 180-4 sections 4.2.3, 5 and 6.4. The 80 round constants
-- are the high fractional bits of successive prime cube roots.

type State = rec
  h arr 8 u64,
  block arr 128 byte,
  used int,
  bytes u64

global k arr 80 u64 = constants ()

fn constants -> arr 80 u64 = {
  var words = arr 80 u64
  words[0] = 0x428a2f98d728ae22
  words[1] = 0x7137449123ef65cd
  words[2] = 0xb5c0fbcfec4d3b2f
  words[3] = 0xe9b5dba58189dbbc
  words[4] = 0x3956c25bf348b538
  words[5] = 0x59f111f1b605d019
  words[6] = 0x923f82a4af194f9b
  words[7] = 0xab1c5ed5da6d8118
  words[8] = 0xd807aa98a3030242
  words[9] = 0x12835b0145706fbe
  words[10] = 0x243185be4ee4b28c
  words[11] = 0x550c7dc3d5ffb4e2
  words[12] = 0x72be5d74f27b896f
  words[13] = 0x80deb1fe3b1696b1
  words[14] = 0x9bdc06a725c71235
  words[15] = 0xc19bf174cf692694
  words[16] = 0xe49b69c19ef14ad2
  words[17] = 0xefbe4786384f25e3
  words[18] = 0x0fc19dc68b8cd5b5
  words[19] = 0x240ca1cc77ac9c65
  words[20] = 0x2de92c6f592b0275
  words[21] = 0x4a7484aa6ea6e483
  words[22] = 0x5cb0a9dcbd41fbd4
  words[23] = 0x76f988da831153b5
  words[24] = 0x983e5152ee66dfab
  words[25] = 0xa831c66d2db43210
  words[26] = 0xb00327c898fb213f
  words[27] = 0xbf597fc7beef0ee4
  words[28] = 0xc6e00bf33da88fc2
  words[29] = 0xd5a79147930aa725
  words[30] = 0x06ca6351e003826f
  words[31] = 0x142929670a0e6e70
  words[32] = 0x27b70a8546d22ffc
  words[33] = 0x2e1b21385c26c926
  words[34] = 0x4d2c6dfc5ac42aed
  words[35] = 0x53380d139d95b3df
  words[36] = 0x650a73548baf63de
  words[37] = 0x766a0abb3c77b2a8
  words[38] = 0x81c2c92e47edaee6
  words[39] = 0x92722c851482353b
  words[40] = 0xa2bfe8a14cf10364
  words[41] = 0xa81a664bbc423001
  words[42] = 0xc24b8b70d0f89791
  words[43] = 0xc76c51a30654be30
  words[44] = 0xd192e819d6ef5218
  words[45] = 0xd69906245565a910
  words[46] = 0xf40e35855771202a
  words[47] = 0x106aa07032bbd1b8
  words[48] = 0x19a4c116b8d2d0c8
  words[49] = 0x1e376c085141ab53
  words[50] = 0x2748774cdf8eeb99
  words[51] = 0x34b0bcb5e19b48a8
  words[52] = 0x391c0cb3c5c95a63
  words[53] = 0x4ed8aa4ae3418acb
  words[54] = 0x5b9cca4f7763e373
  words[55] = 0x682e6ff3d6b2b8a3
  words[56] = 0x748f82ee5defb2fc
  words[57] = 0x78a5636f43172f60
  words[58] = 0x84c87814a1f0ab72
  words[59] = 0x8cc702081a6439ec
  words[60] = 0x90befffa23631e28
  words[61] = 0xa4506cebde82bde9
  words[62] = 0xbef9a3f7b2c67915
  words[63] = 0xc67178f2e372532b
  words[64] = 0xca273eceea26619c
  words[65] = 0xd186b8c721c0c207
  words[66] = 0xeada7dd6cde0eb1e
  words[67] = 0xf57d4f7fee6ed178
  words[68] = 0x06f067aa72176fba
  words[69] = 0x0a637dc5a2c898a6
  words[70] = 0x113f9804bef90dae
  words[71] = 0x1b710b35131c471b
  words[72] = 0x28db77f523047d84
  words[73] = 0x32caab7b40c72493
  words[74] = 0x3c9ebe0a15c9bebc
  words[75] = 0x431d67c49c100d4c
  words[76] = 0x4cc5d4becb3e42b6
  words[77] = 0x597f299cfc657e2a
  words[78] = 0x5fcb6fab3ad6faec
  words[79] = 0x6c44198c4a475817
  words
}

fn start -> State = {
  var state = State { }
  state.h[0] = 0x6a09e667f3bcc908
  state.h[1] = 0xbb67ae8584caa73b
  state.h[2] = 0x3c6ef372fe94f82b
  state.h[3] = 0xa54ff53a5f1d36f1
  state.h[4] = 0x510e527fade682d1
  state.h[5] = 0x9b05688c2b3e6c1f
  state.h[6] = 0x1f83d9abfb41bd6b
  state.h[7] = 0x5be0cd19137e2179
  state
}

-- Addition modulo 2^64 with G's checked unsigned arithmetic.
fn add a u64, b u64 -> u64 = (a >> 1) + (b >> 1) + (a & b & 1) << 1 | (a ^ b) & 1

fn rot x u64, n u64 -> u64 = x >> n | x << 64 - n

fn compress state ref State = {
  var words = arr 80 u64
  for i in 0..16 { for j in 0..8 { words[i] = words[i] << 8 | u64 state.block[i * 8 + j] } }
  for i in 16..80 {
    let x = words[i - 15]
    let y = words[i - 2]
    let a = rot x 1 ^ rot x 8 ^ x >> 7
    let b = rot y 19 ^ rot y 61 ^ y >> 6
    words[i] = add (add words[i - 16] a) (add words[i - 7] b)
  }
  var a = state.h[0]
  var b = state.h[1]
  var c = state.h[2]
  var d = state.h[3]
  var e = state.h[4]
  var f = state.h[5]
  var g = state.h[6]
  var h = state.h[7]
  for i in 0..80 {
    let big1 = rot e 14 ^ rot e 18 ^ rot e 41
    let choose = g ^ e & (f ^ g)
    let temp1 = add (add h big1) (add choose (add k[i] words[i]))
    let big0 = rot a 28 ^ rot a 34 ^ rot a 39
    let maj = a & b ^ a & c ^ b & c
    let temp2 = add big0 maj
    h = g
    g = f
    f = e
    e = add d temp1
    d = c
    c = b
    b = a
    a = add temp1 temp2
  }
  state.h[0] = add state.h[0] a
  state.h[1] = add state.h[1] b
  state.h[2] = add state.h[2] c
  state.h[3] = add state.h[3] d
  state.h[4] = add state.h[4] e
  state.h[5] = add state.h[5] f
  state.h[6] = add state.h[6] g
  state.h[7] = add state.h[7] h
}

fn update state ref State, data str = {
  state.bytes = state.bytes + u64 data.len
  for b in data {
    state.block[state.used] = b
    state.used = state.used + 1
    if state.used == 128 then {
      compress state
      state.used = 0
    }
  }
}

fn finish state ref State -> arr 64 byte = {
  state.block[state.used] = 128
  for i in state.used + 1..128 { state.block[i] = 0 }
  if state.used >= 112 then {
    compress state
    for i in 0..128 { state.block[i] = 0 }
  }
  crypto.putbe state.block[112..120] (state.bytes >> 61)
  crypto.putbe state.block[120..128] (state.bytes << 3)
  compress state
  var out = arr 64 byte
  for i in 0..8 { crypto.putbe out[i * 8..i * 8 + 8] state.h[i] }
  out
}

-- SHA-384 is SHA-512 from other initial values, cut to 48 bytes
-- (FIPS 180-4 sections 5.3.4 and 6.5).
fn sha384 data str -> arr 48 byte = {
  var state = State { }
  state.h[0] = 0xcbbb9d5dc1059ed8
  state.h[1] = 0x629a292a367cd507
  state.h[2] = 0x9159015a3070dd17
  state.h[3] = 0x152fecd8f70e5939
  state.h[4] = 0x67332667ffc00b31
  state.h[5] = 0x8eb44a8768581511
  state.h[6] = 0xdb0c2e0d64f98fa7
  state.h[7] = 0x47b5481dbefa4fa4
  update state data
  let full = finish state
  var out = arr 48 byte
  for i in 0..48 { out[i] = full[i] }
  out
}
