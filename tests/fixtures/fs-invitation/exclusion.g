-- Transfer the actual sealed revision between the two test filesystems. The
-- reader knows the successor head and plaintext metadata on every open attempt.
type Sample = rec descriptor arr 152 byte, inner std.fs.BlobInfo, payload arr 61 byte

fn plain -> str = "Only the remaining member has this epoch key."

fn payloadopens domain ref sys.fs.private_blob.Domain, sample ref Sample -> bool = {
  use sys.fs.private_blob
  var cipher = private_blob.cipher domain sample.descriptor[8..40] true
  store cipher.aad 89 (sha256 sample.inner)
  var body = sample.payload
  let n = (plain ()).len
  if !private_blob.chunk cipher 0 n n body false then return false
  assert sys.fs.blobs.same body[0..n] (plain ())
  true
}

fn currentfile keeper ref std.vault.Link, head std.fs.Digest, sample ref Sample -> bool = {
  use sys.fs sys.fs.membership.journal sys.fs.private_blob
  let ready, selected = private_blob.keys keeper head journal.current.fs head
  assert ready == std.vault.Ok
  var domain = selected
  var groups = buffer fs.epochs.Key
  for saved in fs.epoch_archive.saves { if fs.blobs.same saved.epoch head then push groups saved.key }
  for member in groups {
    var signed = buffer byte
    var clock = u64 0
    assert journal.recovery.retained keeper head member signed clock == std.fs.Ok
    let body = signed[fs.membership.STATEMENT + fs.membership.SIG..signed.len]
    if load u64 signed 0 != fs.membership.statementmagic 0 || load int body 0 != 1 then continue
    let id = try decode std.fs.Digest body[8..40]
    var desc = sys.fs.transfer.carrier id private_blob.DESCRIPTOR
    assert fs.blobs.read desc 0 sample.descriptor == fs.blobs.Ok
    assert fs.blobs.same (sha256 sample.descriptor) id
    let checked, revision = private_blob.parse domain sample.descriptor
    assert checked == fs.blobs.Ok
    if !fs.blobs.same revision.inner[32..64] (sha256 (plain ())) then continue
    sample.inner = revision.inner
    var payload = sys.fs.transfer.carrier revision.payload sample.payload.len
    assert fs.blobs.read payload 0 sample.payload == fs.blobs.Ok
    assert fs.blobs.same (sha256 sample.payload) revision.payload && payloadopens domain sample
    return true
  }
  false
}

fn main startup rchan sys.fs.invite.Boot = {
  use sys.fs sys.fs.invite sys.fs.membership.journal sys.fs.private_blob
  var operator = try invite.bootservice startup
  var keeper = try invite.custody operator
  assert journal.current.count >= 2
  let last = journal.current.count - 1
  let head = journal.current.history[last].head
  var sample = Sample { }
  let ready, account = std.vault.fsaccount keeper
  assert ready == std.vault.Ok
  if fs.blobs.same account.id journal.current.origin then {
    var self = journal.Subject { }
    assert journal.grant keeper self 1 true == std.fs.Ok
    assert currentfile keeper head sample
    let bytes = encode sample
    assert invite.reply (ref operator.port) 0 (encode (u32 bytes.len))
    assert invite.history.sendbytes (ref operator.port) bytes
  } else {
    var bytes = encode sample
    assert invite.read (ref operator.port) bytes
    sample = try decode Sample bytes
    let missing, _ = private_blob.keys keeper head journal.current.fs head
    assert missing != std.vault.Ok
    for i in 0..last {
      let previous = journal.current.history[i].head
      let held, old = private_blob.keys keeper previous journal.current.fs head
      assert held == std.vault.Ok
      var domain = old
      let desc, _ = private_blob.parse domain sample.descriptor
      assert desc == fs.blobs.Integrity && !payloadopens domain sample
    }
    assert invite.reply (ref operator.port) 0 "EXCLUDED"
  }
  invite.finish operator true
}
