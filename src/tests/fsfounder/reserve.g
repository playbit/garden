-- Leave the archive at a durable intermediate point between reservation
-- and owner-pin publication. The host cuts power after the vault replies.
fn main = {
  use sys.fs.membership.journal sys.fs std.vault
  let _, boot = endpoint fs.Mount
  var m = try recv boot
  assert m.error == 0
  let storage = m.archive
  assert recordmount (try storage) == 0 && fs.loadmount m std.fs.Ok true == std.fs.Ok
  let notices = m.notices
  let changes = try notices
  var grant = try recv changes
  let out = grant.out
  let inbox = grant.inbox
  var keeper = vault.link (try out) (try inbox)
  let status, account = vault.fsaccount keeper
  assert status == vault.Ok
  let claim = journal.Founding { load u64 "GRDNFND1" 0, m.filesystem, account, m.first, m.last }
  assert journal.reserve claim == std.fs.Ok
  var magic = arr 8 byte
  assert recordread (fs.physicalkey 1) 0 magic == 88 && fs.blobs.same magic "GRDNFND1"
  fs.filesystem = journal.foundingid claim
  var owner = fs.create.Founder { account = account }
  assert fs.create.prepare keeper owner == std.fs.Ok
  print "founder: reserved archive and allocated vault keys\n"
  let hold, wait = channel bool
  let _ = recv wait
  drop hold
}
