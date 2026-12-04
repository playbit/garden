-- The AP client's existing boot and profile grants. A separately built
-- worker owns the plain record store. Only the verified stream crosses.
fn call worker wchan blobworker.Request, op byte, id std.fs.Digest, stream opt std.quic.Stream -> sys.fs.blobs.Status = {
  let out, inbox = channel sys.fs.blobs.Status
  var job = blobworker.Request { op = op, id = id, reply = out }
  if let ready = stream then {
    var s = ready
    let tx = clone s.out
    let rx = clone s.inbox
    job.tx = Some tx
    job.rx = Some rx
  }
  try send worker job
  try recv inbox
}

fn exchange q ref std.quic.Service, v ref std.vault.Link, p ref sys.ap.Profile, worker wchan blobworker.Request, op byte, id std.fs.Digest -> sys.fs.blobs.Status = {
  use sys.fs.blobs
  let name = p.name[0..p.namesize]
  let _, connected = std.quic.connect q p.ip p.blobport name "garden-blob/2" p.ca[0..p.casize]
  if let c = connected then {
    var conn = c
    let _, ready = std.quic.firststream conn
    if let selected = ready then {
      var stream = selected
      if p.enrolled then {
        use std.ap
        var r = ap.Reader { }
        if !ap.writebytes stream (ap.identify p.account) then return blobs.Unavailable
        var nonce = arr 32 byte
        if !ap.challenge r stream nonce then return blobs.Unavailable
        var proof = ap.AccountProof { }
        let signed = std.vault.accountproof v p.slot name p.account ap.BlobLogin nonce proof
        if !signed || !ap.equal proof.account (arr 16 byte) && !ap.equal proof.account p.account || !ap.writebytes stream proof.frame then return blobs.Unavailable
        var state = ap.Session { }
        if ap.welcome r stream state != ap.Admitted then return blobs.Unavailable
      }
      return call worker op id (Some stream)
    }
  }
  blobs.Unavailable
}

fn reads service std.quic.Service, keeper std.vault.Link, profile sys.ap.Profile, requests rchan sys.fs.transfer.Open -> int = {
  var v = keeper
  var q = service
  var p = profile
  for request in requests {
    var open = request
    if !sys.ap.blobstream q v p open then {
      let _ = send open.reply sys.fs.transfer.Offer { status = sys.fs.blobs.Unavailable }
    }
  }
  0
}

fn retry q ref std.quic.Service, v ref std.vault.Link, p ref sys.ap.Profile, worker wchan blobworker.Request, op byte = {
  use sys.fs.uploads sys.fs
  if !p.enrolled || uploads.jobs.len == 0 then return
  var job = uploads.jobs[0]
  let dest = sys.ap.providerid p
  if job.state != uploads.Pending || !uploads.matches job job.id p.account dest then return
  assert call (clone worker) blobworker.PIN job.id None == fs.blobs.Ok
  print "pending upload pinned\n"
  if exchange q v p worker op job.id == fs.blobs.Ok then {
    uploads.complete job.id p.account dest
    print "retained acknowledgment committed, upload pin released\n"
  } else print "upload remains pending\n"
}

-- This fixture's provider speaks garden-blob/2 alone, so no relay signs
-- the account in. The vault still makes the signing seed from the key the
-- host deposited, and keeps both across boots.
fn enlist v ref std.vault.Link, e ref sys.ap.Enrollment = {
  use sys.ap std.vault
  assert vault.expand v (std.account.keyname e.slot) "app.playbit.account-key.v1" "app.playbit.account.signing.v1" (std.account.signername e.slot) vault.Signs == vault.Ok
  ap.active.slot = e.slot
  ap.active.account = e.account
  ap.active.email = e.email
  ap.active.enrolled = true
  assert vault.put v ap.account.IDENTITY (ap.account.identity ap.active) == vault.Ok
}

fn main = {
  use sys.fs sys.ap sys.fs.uploads std.vault
  let _, input = endpoint ap.Boot
  var boot = try recv input
  var compartment = try recv input
  let service = boot.service
  let setup = boot.profile
  let tovault = compartment.tovault
  let fromvault = compartment.vault
  var q = std.quic.Service { try service }
  var v = vault.link (try tovault) (try fromvault)
  let port = try setup
  let worker, requests = channel blobworker.Request
  let _ = try spawn (prog blobworker.main) "archive" requests
  var closed = false
  var carry = buffer 8000 byte
  let profile = try ap.portrecord (clone port) closed carry
  var enrolling = ap.Enrollment { }
  var p = try ap.profile profile enrolling
  var changed = false
  ap.active = p
  let _ = ap.account.claim enrolling.slot
  let status = ap.account.reload v false changed
  assert status == vault.Ok || status == vault.Absent
  if enrolling.slot != 0 && !ap.active.enrolled then enlist v enrolling
  p = ap.active
  print "blob profile enrolled=" (if p.enrolled then 1 else 0) "\n"
  if uploads.jobs.len == 1 && uploads.jobs[0].state == uploads.Retained then {
    var job = uploads.jobs[0]
    assert p.enrolled && uploads.matches job job.id p.account (ap.providerid p)
    print "reopened retained receipt "
    blobs.hex job.id
    print "\n"
  }
  let dest, requests2 = channel fs.transfer.Open
  ap.serving = true
  let _ = go reads std.quic.Service { clone q.out } (vault.share v) p requests2
  retry q v p (clone worker) blobworker.UPLOAD
  while !closed {
    if let record = ap.portrecord (clone port) closed carry then {
      use sys.fs.blobs
      if record.len == 267 && record[2] == 7 then {
        assert p.enrolled
        let done, reply = channel blobs.Status
        var model = blobworker.Request { op = blobworker.MODEL, length = load int record 3, reply = done }
        for i in 0..256 { model.header[i] = record[11 + i] }
        try send worker model
        assert try recv reply == blobs.Ok
        continue
      }
      assert record.len == 35
      let op = record[2]
      var id = arr 32 byte
      for i in 0..32 { id[i] = record[i + 3] }
      if op == blobworker.PRIVATE_UPLOAD || op == blobworker.PRIVATE_FETCH || op == blobworker.PRIVATE_OFFLINE then {
        assert p.enrolled == (op == blobworker.PRIVATE_UPLOAD)
        let out, answer = channel blobs.Status
        var job = blobworker.Request { op = op, id = id, reply = out }
        if op != blobworker.PRIVATE_OFFLINE then job.objects = Some (clone dest)
        try send worker job
        assert try recv answer == blobs.Ok
        if op == blobworker.PRIVATE_UPLOAD then print "private blob upload complete\n"
        if op == blobworker.PRIVATE_FETCH then print "private blob fetched and authenticated\n"
        if op == blobworker.PRIVATE_OFFLINE then print "private blob reopened offline\n"
      } else if op == 1 || op == 8 then {
        assert p.enrolled
        if op == 1 then assert call (clone worker) blobworker.SEED id None == blobs.Ok
        assert uploads.queue id p.account (ap.providerid p)
        retry q v p (clone worker) blobworker.CUT
      } else if op == 2 then {
        assert p.enrolled && call (clone worker) blobworker.PIN id None == blobs.Ok
        assert uploads.queue id p.account (ap.providerid p)
        retry q v p (clone worker) blobworker.UPLOAD
      } else if op == 3 || op == 5 || op == 6 then {
        assert !p.enrolled && call (clone worker) blobworker.PIN id None == blobs.Unavailable
        let out, answer = channel blobs.Status
        try send worker blobworker.Request { op = blobworker.FETCH, id = id, objects = Some (clone dest), reply = out }
        let result = try recv answer
        if op == 3 then {
          assert result == blobs.Ok
          assert call (clone worker) blobworker.CHECK id None == blobs.Ok
          print "signed-out reader verified original bytes\n"
        } else {
          assert call (clone worker) blobworker.PIN id None == blobs.Unavailable
          if op == 5 then {
            assert result == blobs.Integrity
            print "damaged transfer refused, blob absent\n"
          } else {
            assert result == blobs.Unavailable
            print "interrupted fetch unavailable, blob absent\n"
          }
        }
      } else if op == 9 then {
        assert ap.discoverbase q p (ap.discoverystart ())
        print "discovered read base " (ap.cachedbase p) "\n"
      } else if op == 10 then {
        let base = ap.cachedbase p
        assert base.len > 0
        print "cached read base " base "\n"
      } else if op == 4 then {
        assert !p.enrolled
        assert exchange q v p (clone worker) blobworker.CHECKDENIAL id == blobs.Ok
        print "signed-out put denied\n"
      } else panic "unknown blob fixture request"
    }
  }
}
