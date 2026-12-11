-- Fixed endpoint keys belong only to this fixture. The production caller
-- obtains the two working keys from an enrolled, unlocked vault.
const LENGTH int = 16503

fn domain -> sys.fs.private_blob.Domain = {
  var d = sys.fs.private_blob.Domain { }
  for i in 0..16 { d.filesystem[i] = byte i }
  for i in 0..32 {
    d.epoch[i] = byte (32 + i)
    d.descriptor[i] = byte (64 + i)
    d.payload[i] = byte (96 + i)
  }
  d
}

fn fill bytes view byte, pos int = {
  for i in 0..bytes.len { bytes[i] = byte ((7 + (pos + i) * 13) % 251) }
}

fn fromhex text str -> std.fs.Digest = {
  var digest = arr 32 byte
  fs_wrap.decode text digest
  digest
}

fn inner -> std.fs.BlobInfo = std.fs.blobinfo LENGTH 123456789 987654321 (fromhex "291b5060858a74701e93ded3fdcb7c61f96a3e59d033c29484b921834578975c")

-- Independent Go crypto/aes, cipher.NewGCM, crypto/hmac and crypto/sha256
-- fix every byte of the envelope and both complete chunk ciphertexts.
fn vector = {
  use sys.fs.private_blob sys.fs std.ap
  var context = domain ()
  var salt = arr 32 byte
  for i in 0..32 { salt[i] = byte (128 + i) }
  let canonical = inner ()
  let id = sha256 canonical
  var c = private_blob.cipher context salt true
  store c.aad 89 id
  var part = arr private_blob.RECORD byte
  fill part[0..private_blob.CHUNK] 0
  assert private_blob.chunk c 0 LENGTH private_blob.CHUNK part true
  assert vault.hexsame (sha256 part) "4e8dc4b8283fa642d4d7721195a15b6d1e3c8cc8efba409e1c72bfa704ffa3f5"
  assert !private_blob.chunk c 1 LENGTH private_blob.CHUNK part false
  assert !private_blob.chunk c 0 (LENGTH + 1) private_blob.CHUNK part false
  assert !private_blob.chunk c 0 LENGTH (private_blob.CHUNK - 1) part false
  assert private_blob.chunk c 0 LENGTH private_blob.CHUNK part false
  fill part[0..119] private_blob.CHUNK
  assert private_blob.chunk c 1 LENGTH 119 part[0..135] true
  assert vault.hexsame (sha256 part[0..135]) "4cc2ef3dd5b8f0036aea83b5a8f9e886662a496bd6c1638f39623de1bd711dae"
  var empty = arr 16 byte
  assert private_blob.storedsize 0 == 16
  assert private_blob.chunk c 0 0 0 empty true
  assert private_blob.chunk c 0 0 0 empty false
  empty[15] = empty[15] ^ 1
  assert !private_blob.chunk c 0 0 0 empty false
  let payload = fromhex "f32d3cfdcdeda886e5dcf48c06c11f2d5ff558661835bbac77b86905ac188506"
  var rev = private_blob.Revision { canonical, payload }
  var bytes = private_blob.encode context salt rev
  assert vault.hexsame (sha256 bytes) "df7d14f25dbef3bfa573b792246515af3002ef246141842948bd96dbfbe479d3"
  let ok, decoded = private_blob.parse context bytes
  assert ok == fs.blobs.Ok && ap.equal canonical decoded.inner && ap.equal payload decoded.payload
  bytes[80] = bytes[80] ^ 1
  let bad, _ = private_blob.parse context bytes
  assert bad == fs.blobs.Integrity
}

-- Re-sealing the same immutable revision after a writable fork gets
-- independent ciphertext even with identical epoch working keys.
-- Retrying an acknowledged upload reuses exactly its two stored objects.
fn publish provider ref sys.fs.shared.Provider -> sys.fs.blobs.Status = {
  use sys.fs
  var d = domain ()
  var bytes = arr LENGTH byte
  fill bytes 0
  var plain = fs.blobs.Pin { sha256 (inner ()), inner (), false }
  let kept = fs.transfer.retain bytes plain true
  if kept != fs.blobs.Ok then return kept
  var id = arr 32 byte
  for attempt in 0..2 {
    let status, candidate = fs.private_blob.seal d plain
    if status != fs.blobs.Ok then return status
    if attempt == 1 then assert !fs.blobs.same candidate id
    id = candidate
  }
  for _ in 0..2 {
    let result = fs.private_blob.upload d id provider
    if result != fs.blobs.Ok then return result
  }
  var outer = sys.fs.transfer.carrier id fs.private_blob.DESCRIPTOR
  var encrypted = arr fs.private_blob.DESCRIPTOR byte
  assert fs.blobs.read outer 0 encrypted == fs.blobs.Ok
  let ok, rev = fs.private_blob.parse d encrypted
  assert ok == fs.blobs.Ok
  print "private blob retained "
  blobs.hex id
  print " "
  blobs.hex rev.payload
  print "\n"
  fs.blobs.Ok
}

-- Keep each integration operation in its own coroutine. The public blob
-- worker also serves large models and a mounted filesystem.
fn uploadjob target sys.fs.shared.Provider -> sys.fs.blobs.Status = {
  var provider = target
  publish provider
}

-- Opening cached plaintext and ciphertext still requires the
-- expected epoch and filesystem. No network is available.
fn readjob id std.fs.Digest, target sys.fs.shared.Provider -> sys.fs.blobs.Status = {
  use sys.fs.blobs sys.fs
  var provider = target
  let assigned = inner ()
  var other = assigned
  store other 24 (load int assigned 24 + 1)
  var correct = domain ()
  let before = blobs.pin (sha256 assigned)
  let refused = fs.private_blob.open correct id other provider
  assert refused.status == blobs.Integrity
  assert (blobs.pin (sha256 assigned)).status == before.status
  for test in 0..3 {
    var d = domain ()
    if test == 1 then d.epoch[0] = d.epoch[0] ^ 1
    if test == 2 then d.filesystem[0] = d.filesystem[0] ^ 1
    var opened = fs.private_blob.open d id assigned provider
    if test > 0 then {
      assert opened.status == blobs.Integrity
    } else {
      if opened.status != blobs.Ok then return opened.status
      assert blobs.same opened.pin.descriptor (inner ())
      var bytes = arr 512 byte
      var expected = arr 512 byte
      var pos = 0
      while pos < LENGTH {
        let n = if LENGTH - pos < 512 then LENGTH - pos else 512
        assert blobs.read opened.pin pos bytes[0..n] == blobs.Ok
        fill expected[0..n] pos
        assert blobs.same bytes[0..n] expected[0..n]
        pos = pos + n
      }
      provider = fs.shared.Provider { }
    }
  }
  blobs.Ok
}

fn main = {
  vector ()
  print "private_blob: independent AES-GCM descriptor and chunk vectors passed\n"
}
