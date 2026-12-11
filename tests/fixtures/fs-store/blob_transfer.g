-- The AP client's existing boot and profile grants. A separately built
-- worker owns the plain record store. Only the verified stream crosses.
fn call worker wchan blob_worker.Request, op byte, id std.fs.Digest, stream opt std.quic.Stream -> sys.fs.blobs.Status = {
  let out, inbox = channel sys.fs.blobs.Status
  var job = blob_worker.Request { op = op, id = id, reply = out }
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

-- Ask the production AP owner for exactly the grant a filesystem uploader uses.
fn exchange dest wchan sys.fs.transfer.Open, worker wchan blob_worker.Request, op byte, id std.fs.Digest -> sys.fs.blobs.Status = {
  use sys.fs
  let reply, offered = channel fs.transfer.Offer
  let release, done = channel bool
  if !send dest fs.transfer.Open { upload = true, reply = reply, done = done } then return fs.blobs.Unavailable
  var offer = try recv offered
  if offer.status != fs.blobs.Ok then return offer.status
  let tx = offer.tx
  let rx = offer.rx
  let status = call worker op id (Some std.quic.Stream { try tx, try rx })
  let _ = send release true
  status
}

fn retry dest wchan sys.fs.transfer.Open, p ref sys.ap.Profile, worker wchan blob_worker.Request, op byte = {
  use sys.fs.uploads sys.fs
  if !p.enrolled || uploads.jobs.len == 0 then return
  var job = uploads.jobs[0]
  let provider = sys.ap.providerid p
  if job.state != uploads.Pending || !uploads.matches job job.id p.account provider then return
  assert call (clone worker) blob_worker.PIN job.id None == fs.blobs.Ok
  print "pending upload pinned\n"
  if exchange dest worker op job.id == fs.blobs.Ok then {
    uploads.complete job.id p.account provider
    print "retained acknowledgment committed, upload pin released\n"
  } else print "upload remains pending\n"
}

type RangePeer = rec owner opt cell, switcher opt task int

-- Complete the first PUT, confirm the fixture's second account through the
-- vault, then serve the remaining requests on the newly selected connection.
fn switchpublisher writes rchan sys.fs.transfer.Open, next sys.ap.Enrollment, keeper std.vault.Link, service std.quic.Service -> int = {
  use sys.ap
  var first = try recv writes
  var initial = ap.active
  assert first.upload && ap.uploadstream initial first
  let switched = ap.provision keeper next true
  assert switched.changed && switched.status == std.vault.Ok && std.ap.equal ap.active.account next.account && !std.ap.equal initial.account next.account
  print "range publisher switched accounts after the first PUT\n"
  ap.blobstreams service writes
}

fn main = {
  use sys.fs sys.fs.uploads sys.ap std.vault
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
  let worker, requests = channel blob_worker.Request
  let _ = try spawn prog blob_worker.main "archive" requests
  let cache, jobs = channel blob_worker.Request
  let _ = try spawn prog blob_cache.main "public-cache" jobs
  var profile = try recv port
  while profile.len == 0 { profile = try recv port }
  var enrolling = ap.Enrollment { }
  var p = try ap.profile profile enrolling
  ap.active = p
  let owner = ap.link.start q v
  let provision = ap.provision (vault.share v) enrolling false
  assert provision.status == vault.Ok || provision.status == vault.Absent
  ap.serving = true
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
  let _ = spawn coro ap.blobstreams std.quic.Service { clone q.out } requests2
  retry (clone dest) p (clone worker) blob_worker.UPLOAD
  let ranges, rangejobs = channel range_worker.Request
  var rangepeer = RangePeer { }
  var rangestarted = false
  var replacement = ap.Enrollment { }
  for envelope in port {
    use sys.fs.blobs
    if envelope.len == 0 then continue
    if envelope[0] != 255 then {
      if let selected = ap.profile envelope replacement then assert ap.sameendpoint selected else panic "invalid replacement profile"
      continue
    }
    assert envelope.len > 1 && envelope[0] == 255
    let record = envelope[1..envelope.len]
    if record.len == 265 && record[0] == 7 then {
      assert p.enrolled
      let done, reply = channel blobs.Status
      var model = blob_worker.Request { op = blob_worker.MODEL, length = load int record 1, reply = done }
      for i in 0..256 { model.header[i] = record[9 + i] }
      try send worker model
      assert try recv reply == blobs.Ok
      continue
    }
    if record.len == 52 && record[0] == 14 then {
      if !rangestarted then {
        rangepeer.owner = Some (try spawn prog range_worker.main "range-archive" (clone rangejobs))
        rangestarted = true
      }
      let reply, answer = channel bool
      var job = range_worker.Request { fsop = int record[1], sequence = record[2], offset = load int record 4, length = load int record 12, id = try decode std.fs.Digest record[20..52], reply = reply }
      if replacement.slot != 0 then {
        assert int record[1] == std.fs.SHARE_EXPORT_RANGE && record[3] != 0
        let writes, opens = channel fs.transfer.Open
        rangepeer.switcher = Some (spawn coro switchpublisher opens replacement (vault.share v) (std.quic.Service { clone q.out }))
        replacement = ap.Enrollment { }
        job.objects = Some writes
      } else if record[3] != 0 then job.objects = Some (clone dest)
      try send ranges job
      assert try recv answer
      continue
    }
    assert record.len == 33
    let op = record[0]
    var id = arr 32 byte
    for i in 0..32 { id[i] = record[i + 1] }
    if op >= blob_cache.CACHE_PUBLISH then {
      let out, answer = channel blobs.Status
      try send cache blob_worker.Request { op = op, id = id, objects = Some (clone dest), reply = out }
      assert try recv answer == blobs.Ok
    } else if op == blob_worker.PRIVATE_UPLOAD || op == blob_worker.PRIVATE_FETCH || op == blob_worker.PRIVATE_OFFLINE then {
      assert p.enrolled == (op == blob_worker.PRIVATE_UPLOAD)
      let out, answer = channel blobs.Status
      var job = blob_worker.Request { op = op, id = id, reply = out }
      if op != blob_worker.PRIVATE_OFFLINE then job.objects = Some (clone dest)
      try send worker job
      assert try recv answer == blobs.Ok
      if op == blob_worker.PRIVATE_UPLOAD then print "private blob upload complete\n"
      if op == blob_worker.PRIVATE_FETCH then print "private blob fetched and authenticated\n"
      if op == blob_worker.PRIVATE_OFFLINE then print "private blob reopened offline\n"
    } else if op == 1 || op == 8 then {
      assert p.enrolled
      if op == 1 then assert call (clone worker) blob_worker.SEED id None == blobs.Ok
      assert uploads.queue id p.account (ap.providerid p)
      retry (clone dest) p (clone worker) blob_worker.CUT
    } else if op == 2 then {
      assert p.enrolled && call (clone worker) blob_worker.PIN id None == blobs.Ok
      assert uploads.queue id p.account (ap.providerid p)
      retry (clone dest) p (clone worker) blob_worker.UPLOAD
    } else if op == 3 || op == 5 || op == 6 then {
      assert !p.enrolled && call (clone worker) blob_worker.PIN id None == blobs.Unavailable
      let out, answer = channel blobs.Status
      try send worker blob_worker.Request { op = blob_worker.FETCH, id = id, objects = Some (clone dest), reply = out }
      let result = try recv answer
      if op == 3 then {
        assert result == blobs.Ok
        assert call (clone worker) blob_worker.CHECK id None == blobs.Ok
        print "signed-out reader verified original bytes\n"
      } else {
        assert call (clone worker) blob_worker.PIN id None == blobs.Unavailable
        if op == 5 then {
          assert result == blobs.Integrity
          print "damaged transfer refused, blob absent\n"
        } else {
          assert result == blobs.Unavailable
          print "interrupted fetch unavailable, blob absent\n"
        }
      }
    } else if op == 4 then {
      var account = arr 16 byte
      for i in 0..16 { account[i] = id[i] }
      if p.enrolled then assert !std.ap.equal account (arr 16 byte) && !std.ap.equal account p.account
      let reply, result = channel fs.transfer.Offer
      let _, done = channel bool
      try send dest fs.transfer.Open { account = account, upload = true, reply = reply, done = done }
      var refused = try recv result
      assert refused.status == blobs.Unavailable
      if let _ = refused.tx then panic "unexpected writer grant"
      if let _ = refused.rx then panic "unexpected reader grant"
      if let _ = refused.body then panic "unexpected body grant"
      if p.enrolled then print "other account put denied\n" else print "signed-out put denied\n"
    } else panic "unknown blob fixture request"
  }
  drop owner
}
