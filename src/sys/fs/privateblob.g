-- Retained private revision v1. The public ID hashes the 152 encrypted
-- descriptor bytes. AP v1 stores each ciphertext as an ordinary blob with
-- zero timestamps, so its public metadata contains sizes and hashes of
-- ciphertext. A mounted body write binds the encrypted descriptor ID in
-- its writer statement before publishing the local receipt.
type Domain = rec
  filesystem arr 16 byte,
  epoch std.fs.Digest,
  descriptor arr 32 byte,
  payload arr 32 byte

const CHUNK int = 16384
const DESCRIPTOR int = 152
const RECORD int = CHUNK + 16

-- Slots 18 through 33 are paired with the sixteen file handles.
const SEAL_SLOT int = 18

fn keys vault ref std.vault.Link, epochname str, filesystem arr 16 byte, epoch std.fs.Digest -> std.vault.Status, Domain = {
  let one, dk = std.vault.fsworking vault epochname std.vault.DescriptorKey
  if one != std.vault.Ok then return one, Domain { }
  let two, pk = std.vault.fsworking vault epochname std.vault.PayloadKey
  if two != std.vault.Ok then return two, Domain { }
  std.vault.Ok, Domain { filesystem, epoch, dk, pk }
}

-- One authenticated empty chunk distinguishes separately sealed empty files.
fn chunks size int -> int = if size == 0 then 1 else (size + CHUNK - 1) / CHUNK

fn storedsize size int -> int = size + 16 * chunks size

fn carrier digest std.fs.Digest, size int -> blobs.Pin = {
  let descriptor = std.fs.blobinfo size 0 0 digest
  blobs.Pin { sha256 descriptor, descriptor }
}

type Cipher = rec aad arr 145 byte, rounds arr 240 byte

-- HMAC-SHA256 selects a per-object AES-256 key from the vault's
-- purpose-specific working key. The independent 256-bit salt is drawn
-- once for each seal. Retransmission reads the already retained bytes.
fn cipher domain ref Domain, salt str, payload bool -> Cipher = {
  var c = Cipher { }
  store c.aad 0 (load u64 "GRDNEBL1" 0)
  store c.aad 8 domain.filesystem
  store c.aad 24 domain.epoch
  for i in 0..32 { c.aad[56 + i] = salt[i] }
  c.aad[88] = if payload then byte 2 else byte 1
  let key = if payload then std.quic.crypto.hmac domain.payload c.aad[0..89] else std.quic.crypto.hmac domain.descriptor c.aad[0..89]
  c.rounds = std.ap.crypto.schedule key
  c
}

-- Encrypted descriptor: magic || salt || AEAD(canonical GRDNBLB1
-- descriptor || SHA-256 of every stored payload chunk and tag).
type Revision = rec inner std.fs.BlobInfo, payload std.fs.Digest

fn encode domain ref Domain, salt std.fs.Digest, revision ref Revision -> arr DESCRIPTOR byte = {
  var out = arr DESCRIPTOR byte
  store out 0 (load u64 "GRDNEBL1" 0)
  store out 8 salt
  store out 40 revision.inner
  store out 104 revision.payload
  let c = cipher domain salt false
  assert std.quic.crypto.gcmseal c.rounds (arr 12 byte) 0 c.aad[0..89] out[40..DESCRIPTOR]
  out
}

fn parse domain ref Domain, bytes str -> blobs.Status, Revision = {
  if bytes.len != DESCRIPTOR || !blobs.same bytes[0..8] "GRDNEBL1" then return blobs.Integrity, Revision { }
  let c = cipher domain bytes[8..40] false
  var body = arr 112 byte
  for i in 0..112 { body[i] = bytes[40 + i] }
  if !std.quic.crypto.gcmopen c.rounds (arr 12 byte) 0 c.aad[0..89] body then return blobs.Integrity, Revision { }
  if !blobs.same body[0..8] "GRDNBLB1" then return blobs.Integrity, Revision { }
  let size = load int body 8
  if size < 0 || size > blobs.CAPACITY - blobs.HEADER then return blobs.Integrity, Revision { }
  if storedsize size > blobs.CAPACITY - blobs.HEADER then return blobs.Full, Revision { }
  blobs.Ok, Revision { try decode std.fs.BlobInfo body[0..64], try decode std.fs.Digest body[64..96] }
}

-- Authenticate each chunk's canonical plaintext revision, logical offset,
-- complete file length and this chunk's length (all u64 little-endian).
-- The low 64 bits of the GCM nonce hold its big-endian chunk number.
fn chunk c ref Cipher, index int, size int, n int, body view byte, encrypt bool -> bool = {
  store c.aad 121 (index * CHUNK)
  store c.aad 129 size
  store c.aad 137 n
  if encrypt then std.quic.crypto.gcmseal c.rounds (arr 12 byte) (u64 index) c.aad body else std.quic.crypto.gcmopen c.rounds (arr 12 byte) (u64 index) c.aad body
}

-- A private record edit is invisible to namespace and pin lookups. Keep
-- large chunk buffers in this synchronous function, off the coroutine frame.
fn convertchunk c ref Cipher, source ref blobs.Pin, size int, index int, encrypt bool -> blobs.Status = {
  let pos = index * CHUNK
  let wirepos = pos + index * 16
  let n = if size - pos < CHUNK then size - pos else CHUNK
  var body = arr RECORD byte
  let read = if encrypt then blobs.read source pos body[0..n] else blobs.read source wirepos body[0..n + 16]
  if read != blobs.Ok then return read
  writechunk c transfer.FETCH_SLOT size index body[0..n + 16] encrypt
}

fn writechunk c ref Cipher, slot int, size int, index int, body view byte, encrypt bool -> blobs.Status = {
  let pos = index * CHUNK
  let wirepos = pos + index * 16
  let n = body.len - 16
  if !chunk c index size n body encrypt then return blobs.Integrity
  if !encrypt && n == 0 then return blobs.Ok
  let off = if encrypt then wirepos else pos
  let count = if encrypt then n + 16 else n
  let wrote = recordedit slot (blobs.HEADER + off) body[0..count]
  if wrote < 0 then blobs.failure wrote else blobs.Ok
}

-- The file worker owns a private source and a separate ciphertext draft
-- until the verifier admits the completed statement or the handle closes.
type Staged = rec payload blobs.Pin, descriptor arr DESCRIPTOR byte, retained bool

fn draftchunk c ref Cipher, file int, size int, index int -> blobs.Status = {
  let pos = index * CHUNK
  let n = if size - pos < CHUNK then size - pos else CHUNK
  var body = arr RECORD byte
  if files[file].spilled then {
    let read = recordeditread file (blobs.HEADER + pos) body[0..n]
    if read < 0 then return blobs.failure read
  } else {
    for j in 0..n { body[j] = stages[file][pos + j] }
  }
  writechunk c (SEAL_SLOT + file) size index body[0..n + 16] true
}

fn stage domain ref Domain, file int, owner int, token std.fs.Token, inner std.fs.BlobInfo, out ref Staged -> std.fs.Status = {
  use std.fs
  let size = load int inner 8
  if size < 0 || size > blobs.CAPACITY - blobs.HEADER || storedsize size > blobs.CAPACITY - blobs.HEADER then return fs.Full
  var salt = arr 32 byte
  if !randombytes salt then return fs.Unavailable
  let cleared = recordadopt (SEAL_SLOT + file) 0
  if cleared < 0 then return status (blobs.failure cleared)
  var c = cipher domain salt true
  store c.aad 89 (sha256 inner)
  let count = chunks size
  for i in 0..count {
    if !authorized owner || slot owner token != file || !blobs.same domain.epoch epocharchive.selected.head then return fs.Conflict
    let wrote = draftchunk c file size i
    if wrote != blobs.Ok then return status wrote
    if i + 1 < count then yield ()
  }
  let checked, retained = blobs.prepare (SEAL_SLOT + file) (storedsize size) 0 0 (ref files[file].hashstate)
  if checked.status != blobs.Ok then return status checked.status
  let digest = try decode fs.Digest checked.pin.descriptor[32..64]
  var revision = Revision { inner, digest }
  out = Staged { checked.pin, encode domain salt revision, retained }
  fs.Ok
}

fn install file int, staged ref Staged, sync bool -> blobs.Status = {
  if staged.retained then {
    let cleared = recordadopt (SEAL_SLOT + file) 0
    if cleared < 0 then return blobs.failure cleared
  } else {
    let adopted = blobs.adopt (SEAL_SLOT + file) (load int staged.payload.descriptor 8)
    if adopted != blobs.Ok then return adopted
    let kept = blobs.install staged.payload sync
    if kept.status != blobs.Ok then return kept.status
  }
  var desc = carrier (sha256 staged.descriptor) DESCRIPTOR
  transfer.retain staged.descriptor desc sync
}

fn convert domain ref Domain, salt str, inner std.fs.BlobInfo, source ref blobs.Pin, encrypt bool, live (fn -> bool) -> blobs.Result = {
  if !transfer.acquire () then return blobs.Result { status = blobs.Busy }
  let result = convertowned domain salt inner source encrypt { live () }
  let cleared = recordadopt transfer.FETCH_SLOT 0
  transfer.release ()
  if cleared < 0 then return blobs.Result { status = blobs.failure cleared }
  result
}

-- Check every plaintext byte against the authenticated inner descriptor
-- before publishing. An empty decoded body has no bytes to adopt.
fn convertowned domain ref Domain, salt str, inner std.fs.BlobInfo, source ref blobs.Pin, encrypt bool, live (fn -> bool) -> blobs.Result = {
  let size = load int inner 8
  let length = if encrypt then storedsize size else size
  let cleared = recordadopt transfer.FETCH_SLOT 0
  if cleared < 0 then return blobs.Result { status = blobs.failure cleared }
  var c = cipher domain salt true
  let id = sha256 inner
  store c.aad 89 id
  let count = chunks size
  for i in 0..count {
    if !live () then return blobs.Result { status = blobs.Unavailable }
    let status = convertchunk c source size i encrypt
    if status != blobs.Ok then return blobs.Result { status = status }
    if i + 1 < count then yield ()
  }
  let created = if encrypt then 0 else load int inner 16
  let modified = if encrypt then 0 else load int inner 24
  let expected = if encrypt then id[0..0] else id[0..32]
  transfer.finishdraft length created modified expected { live () }
}

fn seal domain ref Domain, plain ref blobs.Pin -> blobs.Status, std.fs.Digest = {
  var phase = Idle
  let checked = blobs.openpin plain.id phase
  if checked.status != blobs.Ok then return checked.status, arr 32 byte
  if !blobs.same checked.pin.descriptor plain.descriptor then return blobs.Integrity, arr 32 byte
  let size = load int plain.descriptor 8
  if size < 0 || size > blobs.CAPACITY - blobs.HEADER || storedsize size > blobs.CAPACITY - blobs.HEADER then return blobs.Full, arr 32 byte
  var salt = arr 32 byte
  if !randombytes salt then return blobs.Unavailable, arr 32 byte
  let data = convert domain salt plain.descriptor plain true { true }
  if data.status != blobs.Ok then return data.status, arr 32 byte
  let digest = try decode std.fs.Digest data.pin.descriptor[32..64]
  var revision = Revision { plain.descriptor, digest }
  let bytes = encode domain salt revision
  let id = sha256 bytes
  var target = carrier id DESCRIPTOR
  let saved = transfer.retain bytes target true
  if saved != blobs.Ok then return saved, arr 32 byte
  blobs.Ok, id
}

-- A cached carrier's ID binds its zero times, exact size and raw digest.
fn local expected ref blobs.Pin -> blobs.Result = locallive expected { true }

fn locallive expected ref blobs.Pin, live (fn -> bool) -> blobs.Result = {
  let found = blobs.openlive expected.id { live () }
  if found.status == blobs.Ok && !blobs.same found.pin.descriptor expected.descriptor then return blobs.Result { status = blobs.Integrity }
  found
}

-- Upload payload first. When the descriptor receives RETAINED, every
-- object needed to open this revision is already present at the provider.
fn upload domain ref Domain, id std.fs.Digest, provider ref shared.Provider -> blobs.Status = uploadchecked domain id provider (arr 16 byte) {
  true
}

fn uploadchecked domain ref Domain, id std.fs.Digest, provider ref shared.Provider, account arr 16 byte, live (fn -> bool) -> blobs.Status = {
  var desc = carrier id DESCRIPTOR
  let found = local desc
  if found.status != blobs.Ok then return found.status
  var bytes = arr DESCRIPTOR byte
  let read = blobs.read desc 0 bytes
  if read != blobs.Ok then return read
  let status, revision = parse domain bytes
  if status != blobs.Ok then return status
  var payload = carrier revision.payload (storedsize (load int revision.inner 8))
  let got = local payload
  if got.status != blobs.Ok then return got.status
  if !live () then return blobs.Unavailable
  let sent = shared.put payload provider account
  if sent != blobs.Ok then return sent
  if !live () then return blobs.Unavailable
  shared.put desc provider account
}

-- The public ID addresses the descriptor ciphertext directly at GET. Carry
-- the profile’s read base forward to its payload carrier on a miss.
-- The writer statement binds this body assignment, including its timestamps.
fn open domain ref Domain, id std.fs.Digest, expected std.fs.BlobInfo, provider ref shared.Provider -> blobs.Result = openchecked domain id expected provider {
  true
}

fn openchecked domain ref Domain, id std.fs.Digest, expected std.fs.BlobInfo, provider ref shared.Provider, live (fn -> bool) -> blobs.Result = {
  var desc = carrier id DESCRIPTOR
  let found = locallive desc { live () }
  var bytes = arr DESCRIPTOR byte
  var base = buffer 1024 byte
  if found.status == blobs.Ok then {
    let read = blobs.read desc 0 bytes
    if read != blobs.Ok then return blobs.Result { status = read }
  } else if found.status == blobs.Unavailable then {
    if let port = provider.out then {
      provider.out = Some (clone port)
      var meta = transfer.object port id DESCRIPTOR ""
      if meta.status != blobs.Ok then return blobs.Result { status = meta.status }
      if meta.base.len == 0 then return blobs.Result { status = blobs.Integrity }
      for b in meta.base { push base b }
      if let input = meta.body then {
        let read = transfer.receivebody input bytes.len { pos data =>
          for i in 0..data.len { bytes[pos + i] = data[i] }
          blobs.Ok
        }
        if read != blobs.Ok then return blobs.Result { status = read }
      } else return blobs.Result { status = blobs.Unavailable }
    } else return blobs.Result { status = blobs.Unavailable }
  } else return found
  if !live () then return blobs.Result { status = blobs.Unavailable }
  if !blobs.same (sha256 bytes) id then return blobs.Result { status = blobs.Integrity }
  let status, revision = parse domain bytes
  if status != blobs.Ok then return blobs.Result { status = status }
  if !blobs.same revision.inner expected then return blobs.Result { status = blobs.Integrity }
  var payload = carrier revision.payload (storedsize (load int revision.inner 8))
  let got = locallive payload { live () }
  if got.status == blobs.Unavailable then {
    if let port = provider.out then {
      provider.out = Some (clone port)
      let fetched = transfer.fetchlive port payload.id base false { live () }
      if fetched != blobs.Ok then return blobs.Result { status = fetched }
    } else return got
  } else if got.status != blobs.Ok then return got
  let verified = convert domain bytes[8..40] revision.inner payload false { live () }
  if verified.status != blobs.Ok then return verified
  if found.status == blobs.Unavailable then {
    let saved = transfer.retain bytes desc true
    if saved != blobs.Ok then return blobs.Result { status = saved }
  }
  verified
}
