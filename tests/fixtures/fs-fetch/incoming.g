-- A real upload from a separate cell's store leaves the receiving filesystem
-- with only the signed assignment. Its first ordinary OPEN must fetch it.
type Upload = rec domain sys.fs.private_blob.Domain, provider wchan sys.fs.transfer.Open, reply wchan std.fs.Digest

fn text -> str = "private bytes delivered to an enrolled Garden"
fn descriptor -> std.fs.BlobInfo = std.fs.blobinfo (text ()).len 123 456 (sha256 (text ()))

fn upload inbox rchan Upload = {
  use sys.fs
  var job = try recv inbox
  var pin = fs.blobs.Pin { sha256 (descriptor ()), descriptor (), false }
  assert fs.transfer.retain (text ()) pin true == fs.blobs.Ok
  let sealed, locator = fs.private_blob.seal (ref job.domain) pin
  assert sealed == fs.blobs.Ok
  var remote = fs.shared.Provider { Some (clone job.provider) }
  assert fs.private_blob.upload (ref job.domain) locator remote == fs.blobs.Ok
  try send job.reply locator
}

fn incoming keeper ref std.vault.Link, subject sys.fs.membership.journal.Subject, head std.fs.Digest, id std.fs.Digest, file int, name str, expected std.fs.BlobInfo -> sys.fs.epochs.Key = {
  use sys.fs sys.fs.membership.journal sys.fs.resolver std.vault
  var mount = fs.epoch
  mount[0] = mount[0] ^ u64 file
  let prefix = fs.membership.author fs.filesystem subject.id mount
  let stamp = resolver.Stamp { 1, prefix, u64 file }
  let edit = resolver.Edit { stamp = stamp, fs = 1, author = prefix[0] }
  var facts = buffer resolver.Fact
  let fields = resolver.Fields { body = resolver.Value { stamp, encode expected } }
  push facts resolver.Fact { op = resolver.Birth, id = file, parent = 1, name = name, rank = 1, origin = stamp, fields = fields }
  let save = fs.epochs.Save { epoch = head, key = fs.epochs.Key { publication = fs.publication.token stamp }, edit = edit, count = 1 }
  let event = fs.epoch_wire.statement save facts
  var signed = buffer byte
  var objects = buffer std.fs.Digest
  push objects id
  assert journal.signedgroup subject head mount 1 0 event objects keeper signed == std.fs.Ok
  var verified = buffer byte
  assert fs.membership.statement journal.current signed verified == std.fs.Ok
  let ready, working = vault.fsworking keeper head vault.GroupKey
  assert ready == vault.Ok
  assert journal.retaingroup working head signed true == std.fs.Ok
  var receipt = fs.Saved { }
  assert fs.epoch_archive.receive verified receipt true == std.fs.Ok
  fs.epochs.Key { fs.publication.token stamp, sha256 signed[0..fs.membership.STATEMENT] }
}

fn main = {
  use sys.fs sys.fs.membership.journal
  let _, boot = endpoint fs.Mount
  var m = try recv boot
  let archive = m.archive
  assert m.error == 0 && recordmount (try archive) == 0
  assert fs.loadmount m std.fs.Ok true == std.fs.Ok
  let notices = m.notices
  let changes = try notices
  var grant = try recv changes
  let out = grant.out
  let inbox = grant.inbox
  var keeper = std.vault.link (try out) (try inbox)
  var subject = journal.Subject { }
  assert journal.grant keeper subject 1 true == std.fs.Ok
  let head = fs.epoch_archive.selected.head
  let keys, domain = fs.private_blob.keys keeper head fs.filesystem head
  assert keys == std.vault.Ok
  let work, jobs = channel Upload 1
  let reply, ids = channel std.fs.Digest 1
  let _ = try spawn cell upload "publisher" jobs
  let provider = m.provider
  try send work Upload { domain, try provider, reply }
  let locator = try recv ids
  let retained = incoming keeper subject head locator 1000 "received" (descriptor ())
  let mismatch = incoming keeper subject head locator 1001 "wrong times" (std.fs.blobinfo (text ()).len 124 456 (sha256 (text ())))
  let withdrawn = incoming keeper subject head locator 1002 "withdrawn" (descriptor ())
  let token = rotation.pinned ()
  rotation.keep keeper subject retained mismatch
  assert !fs.epochs.contains fs.epoch_archive.selected.admitted withdrawn
  assert journal.grant keeper subject 1 false == std.fs.Ok
  fs.leases[0] = fs.Lease { owner = 1, bound = true, selection = subject.stamp.selection }
  let i = fs.slot 1 token
  fs.files[i].hashstate = fs.Hashing
  let historical = journal.readassignment keeper subject 1 1 token
  assert historical.status == std.fs.Ok
  let assigned = try historical.assigned
  assert fs.blobs.same assigned.domain.epoch head && fs.blobs.same assigned.id locator
  assert (fs.blobs.pin (sha256 (descriptor ()))).status == fs.blobs.Unavailable
  var carrier = sys.fs.transfer.carrier locator fs.private_blob.DESCRIPTOR
  assert (fs.private_blob.local carrier).status == fs.blobs.Unavailable
  print "receiver: signed metadata only, encrypted file uploaded\n"
}
