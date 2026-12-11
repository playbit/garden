-- Independent Go 1.26.1 crypto/hpke fixtures for the v1 envelope.
-- NewPrivateKey(00..1f), HKDFSHA256(), AES256GCM(), and the bytes from
-- binding(ctx) passed to both NewSender and Seal. Go's NewRecipient/Open
-- also opened the deterministic Garden envelope with coins 60..9f.
fn decode text str, dst view byte = {
  assert text.len == 2 * dst.len
  for i in 0..dst.len {
    dst[i] = std.quic.x509.digit text[2 * i] << 4 | std.quic.x509.digit text[2 * i + 1]
  }
}

fn gofixture dst view byte = {
  decode "01da35eb5e2534258e533a9fdf5d39948e77bb1c053afdc73c6d0b8841461f3b5bfba5eb7e3a5d6d0316b95a1b78b6f3fcd59843cf49785387c8e98db00a822e" dst[0..64]
  decode "6144f9ad82f9c3619c9de3814100865eb52d9dc844a7572fc65833068b3cf58fe24cf953460935a3803368d61eaafb566353ef9c69fc685d3f473b44e38be35a" dst[64..128]
  decode "55deae378815a39610c308c80744d2b9ee5e538755958ffadcc282c11fdddd259fb009b576e110fa5e508100cdf33468451349faa21eeab54349d6d376ee6cbe" dst[128..192]
  decode "48e68eb59c3bbc3b9f57d9fecd8832c128e28b761551d242c69f0b3761267d4c06aa8820177439c48c6d23c750707822bbf8a4fc894ada5e32fdc08816eb40dd" dst[192..256]
  decode "272df02035527b0be239fb5423f995133388265708b172eb0250a0fde33933b20ba4214a402650c34006f62d6ee4afaca85d873a0f7c47f5b35677cb5cfd82e2" dst[256..320]
  decode "a949da4ce7662d722343f0ab3d44223d900cbab0394274d6fa6f0de325a1b99d6c391206f076cefeacebe78a6354eff5d0ed058f2a2861ee1777f74d4a9c9236" dst[320..384]
  decode "40751707a65f4855142c39e2695b57f8a4aee294ee3e37a5a9c1f9662f376dfbaa747ee4952586473995a2dccf4a61c91bc05c863bb1415a14eff6f26148c259" dst[384..448]
  decode "2a2873907bbbb32e220fc05f7e63d2d01fc81c56d3e7c95bf75c5822948384831817daf70c449558b28bbc4d4904283beef5fa76dac2a831bd3beae9457bf8e2" dst[448..512]
  decode "3fad8233a374cd5be82e85d5b4beabde6351f5b0b69d18428c1a5733f531bcdd3e245bdfae47de81683efceb75918c3b673e1fb015976d33c11671be10858343" dst[512..576]
  decode "1227ba412f12ed36c29512f41f0e53162c8b56fea80423aab5f0edadc244fc9d8d304817c6c5de4aa8dc754f5f06f3537fff35ecc45d48b2e1f34123b8c60e51" dst[576..640]
  decode "a71156b4eefa68643ffe2daf1251eb5f8f40108cd739a18a74b96bd3e8aa42810f682bf1f38b30f8501d1ffea65a525c67a7cc797e9c6179cb14dc1b2dc9accf" dst[640..704]
  decode "ea439efa70419f4a7f16adcbbc57284c3b9cc7ffc4a37723da0ec83f96f3b5bdd445fbdb89ac48fe6c28d6e048e1982d7ef1687dc2fa459963f72e864ea6dd7d" dst[704..768]
  decode "b4a3cfa0c29eaf1ee1aa09d3b49bc21285286a21903cbd6e2ab0cdde479af4fadbe653ff70f4dbea21c073e75cb2984ed87f54abe4f8a27f6f4295a73647f57c" dst[768..832]
  decode "b33f12876fc5eb0b745925dfbfe6400be990cab23e5dacd9ef5344b2afdbcf3ba8f94883d1d2be1f3b77a5c5d35dfd853d49df3c1e31a92aae5436e671a88671" dst[832..896]
  decode "20d597643d9ff0e7fd193350d15af40d2254b3c7d035c37e8e69d175f00eca83988f1ec53952b81c345defbce7bae08f4758b190b5f397c431fddef28c54b701" dst[896..960]
  decode "722a9d0d71a6cc8be5ca1990e68b40c492810aad2da07bc9311e73838b4abb1c1ff61324795e4c02151bb5d2dc8a8cc44297f125e4d2693506ad415fffd3145b" dst[960..1024]
  decode "48a314eed815def2d9ffc63b9689fc1f742151b5558ee6549c0b7677ecf9056ae7680a4b06624c24ee2d5d4d220bc9fada94d7646ecc38e449b24de4adffc1db" dst[1024..1088]
  decode "d973d4586601dd98d8b438be60a71fad983a4ae2d142e2ce44df54bd0cd2029522e99fa6f18a859aa4418e2f444f4815c19c9578eec3721815ab20dbf7c349ad" dst[1088..1152]
  decode "9f5e769f3701f383e43ddc3d022c66f1fe" dst[1152..1169]
}

-- No failed parse, KEM decapsulation, or AEAD tag check may release the
-- epoch secret. Check every output byte, including malformed inputs.
fn reject seed str, ctx ref std.fs_wrap.Context, wrapped str = {
  var dst = arr 32 byte
  for i in 0..32 { dst[i] = 0xa5 }
  assert !std.fs_wrap.open seed ctx wrapped dst
  for b in dst { assert b == 0xa5 }
}

fn mixkeys first str, second str, coins str, secret str, ctx ref std.fs_wrap.Context, seed str = {
  var mixed = arr 1216 byte
  var wrap = arr 1169 byte
  for i in 0..1184 { mixed[i] = first[i] }
  for i in 1184..1216 { mixed[i] = second[i] }
  assert std.fs_wrap.seal mixed ctx coins secret wrap
  reject seed ctx wrap
}

-- FIPS 203 section 7.2. Adjacent 12-bit key coefficients share a byte.
-- Check each side of it against q = 0xd01. Keep X25519 valid.
fn main = {
  use std.fs_wrap std.ap
  var seed = arr 32 byte
  var secret = arr 32 byte
  var coins = arr 64 byte
  var ctx = fs_wrap.Context { }
  ctx.usage = fs_wrap.EPOCH_SECRET
  for i in 0..16 { ctx.filesystem[i] = byte (16 + i) }
  for i in 0..32 {
    seed[i] = byte i
    secret[i] = byte (192 + i)
    ctx.epoch[i] = byte (32 + i)
    ctx.recipient[i] = byte (64 + i)
  }
  for i in 0..64 { coins[i] = byte (96 + i) }
  var key = arr 1216 byte
  var wrapped = arr 1169 byte
  assert fs_wrap.publickey seed key
  assert fs_wrap.seal key ctx coins secret wrapped
  var recovered = arr 32 byte
  assert fs_wrap.open seed ctx wrapped recovered
  assert ap.equal recovered secret
  assert vault.hexsame (sha256 key) "c9a3565ffde4f72b51661be391ee13e46378d7f06dd5c8bf5af9d2cfb5b8336b"
  assert vault.hexsame (sha256 wrapped) "b469aaa67d77d5fdd9b01b0de9eb1f25d74ae7f791eebdc51486948cd7dd1c1d"
  gofixture wrapped
  assert fs_wrap.open seed ctx wrapped recovered
  assert ap.equal recovered secret
  ctx.filesystem[0] = ctx.filesystem[0] ^ 1
  reject seed ctx wrapped
  ctx.filesystem[0] = ctx.filesystem[0] ^ 1
  ctx.epoch[31] = ctx.epoch[31] ^ 1
  reject seed ctx wrapped
  ctx.epoch[31] = ctx.epoch[31] ^ 1
  ctx.recipient[2] = ctx.recipient[2] ^ 1
  reject seed ctx wrapped
  ctx.recipient[2] = ctx.recipient[2] ^ 1
  ctx.usage = 2
  reject seed ctx wrapped
  assert !fs_wrap.seal key ctx coins secret wrapped
  ctx.usage = fs_wrap.EPOCH_SECRET
  reject seed[0..31] ctx wrapped
  reject seed ctx wrapped[1..1169]
  wrapped[0] = 2
  reject seed ctx wrapped
  wrapped[0] = fs_wrap.VERSION
  wrapped[1] = wrapped[1] ^ 1
  reject seed ctx wrapped
  wrapped[1] = wrapped[1] ^ 1
  wrapped[1168] = wrapped[1168] ^ 1
  reject seed ctx wrapped
  wrapped[1168] = wrapped[1168] ^ 1
  for i in 1089..1121 { wrapped[i] = 0 }
  reject seed ctx wrapped
  var otherseed = arr 32 byte
  var other = arr 1216 byte
  assert fs_wrap.publickey otherseed other
  mixkeys other key coins secret ctx seed
  mixkeys key other coins secret ctx seed
  assert !fs_wrap.publickey seed[0..31] other
  assert !fs_wrap.publickey seed other[0..1215]
  assert !fs_wrap.seal key[0..1215] ctx coins secret wrapped
  assert !fs_wrap.seal key ctx coins[1..64] secret wrapped
  assert !fs_wrap.seal key ctx coins secret[1..32] wrapped
  assert !fs_wrap.seal key ctx coins secret wrapped[1..1169]
  assert !fs_wrap.open seed ctx wrapped recovered[1..32]
  for i in 1184..1216 { other[i] = 0 }
  assert !fs_wrap.seal other ctx coins secret wrapped
  other = key
  other[0] = 1
  other[1] = 13
  assert !fs_wrap.seal other ctx coins secret wrapped
  other = key
  other[1] = 16
  other[2] = 208
  assert !fs_wrap.seal other ctx coins secret wrapped
  print "fs_wrap: Go HPKE interoperability, context binding and private-component checks passed\n"
}
