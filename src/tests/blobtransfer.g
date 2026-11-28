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

fn exchange q ref std.quic.Service, p ref sys.ap.Profile, worker wchan blobworker.Request, op byte, id std.fs.Digest -> sys.fs.blobs.Status = {
  let name = p.name[0..p.namesize]
  let status, connected = std.quic.connect q p.ip p.port name "garden-blob/1" p.ca[0..p.casize]
  if let c = connected then {
    var conn = c
    let opened, ready = std.quic.firststream conn
    if let selected = ready then {
      var stream = selected
      if op != blobworker.FETCH && p.enrolled then {
        var r = std.ap.Reader { }
        if !std.ap.writebytes stream (std.ap.identify p.account) then return sys.fs.blobs.Unavailable
        let nonce = std.ap.challenge r stream
        if nonce.len != 32 || !std.ap.writebytes stream (std.ap.proof name p.account p.seed std.ap.BlobLogin nonce) then return sys.fs.blobs.Unavailable
        var state = std.ap.Session { }
        if std.ap.welcome r stream state != std.ap.Admitted then return sys.fs.blobs.Unavailable
      }
      return call worker op id (Some stream)
    }
  }
  sys.fs.blobs.Unavailable
}

fn provider p ref sys.ap.Profile -> std.fs.Digest = {
  var material = buffer 288 byte
  for b in sha256 p.ca[0..p.casize] { push material b }
  push material (byte (p.port >> 8))
  push material (byte (p.port & 255))
  for b in p.name[0..p.namesize] { push material b }
  sha256 material
}

fn retry q ref std.quic.Service, p ref sys.ap.Profile, worker wchan blobworker.Request, op byte = {
  if !p.enrolled || sys.fs.uploads.jobs.len == 0 then return
  var job = sys.fs.uploads.jobs[0]
  let dest = provider p
  if job.state != sys.fs.uploads.Pending || !sys.fs.uploads.matches job job.id p.account dest then return
  assert call (clone worker) blobworker.PIN job.id None == sys.fs.blobs.Ok
  print "pending upload pinned\n"
  if exchange q p worker op job.id == sys.fs.blobs.Ok then {
    sys.fs.uploads.complete job.id p.account dest
    print "retained acknowledgment committed, upload pin released\n"
  } else print "upload remains pending\n"
}

fn main = {
  let back, input = endpoint sys.ap.Boot
  var boot = try recv input
  let service = boot.service
  let setup = boot.profile
  var q = std.quic.Service { try service }
  let port = try setup
  let worker, requests = channel blobworker.Request
  let archive = try spawn (prog blobworker.main) "archive" requests
  var closed = false
  var carry = buffer 8000 byte
  let profile = try sys.ap.portrecord (clone port) closed carry
  var p = try sys.ap.profile profile false
  print "blob profile enrolled=" (if p.enrolled then 1 else 0) "\n"
  if sys.fs.uploads.jobs.len == 1 && sys.fs.uploads.jobs[0].state == sys.fs.uploads.Retained then {
    var job = sys.fs.uploads.jobs[0]
    assert p.enrolled && sys.fs.uploads.matches job job.id p.account (provider p)
    print "reopened retained receipt "
    blobs.hex job.id
    print "\n"
  }
  retry q p (clone worker) blobworker.UPLOAD
  while !closed {
    if let record = sys.ap.portrecord (clone port) closed carry then {
      assert record.len == 35
      let op = record[2]
      var id = arr 32 byte
      for i in 0..32 { id[i] = record[i + 3] }
      if op == 1 then {
        assert p.enrolled && call (clone worker) blobworker.SEED id None == sys.fs.blobs.Ok
        assert sys.fs.uploads.queue id p.account (provider p)
        retry q p (clone worker) blobworker.CUT
      } else if op == 2 then {
        assert p.enrolled && call (clone worker) blobworker.PIN id None == sys.fs.blobs.Ok
        assert sys.fs.uploads.queue id p.account (provider p)
        retry q p (clone worker) blobworker.UPLOAD
      } else if op == 3 || op == 5 || op == 6 then {
        assert !p.enrolled && call (clone worker) blobworker.PIN id None == sys.fs.blobs.Unavailable
        let result = exchange q p (clone worker) blobworker.FETCH id
        if op == 3 then {
          assert result == sys.fs.blobs.Ok
          assert call (clone worker) blobworker.CHECK id None == sys.fs.blobs.Ok
          print "signed-out reader verified original bytes\n"
        } else {
          assert call (clone worker) blobworker.PIN id None == sys.fs.blobs.Unavailable
          if op == 5 then {
            assert result == sys.fs.blobs.Integrity
            print "damaged transfer refused, blob absent\n"
          } else {
            assert result == sys.fs.blobs.Unavailable
            print "interrupted fetch unavailable, blob absent\n"
          }
        }
      } else if op == 4 then {
        assert !p.enrolled
        assert exchange q p (clone worker) blobworker.CHECKDENIAL id == sys.fs.blobs.Ok
        print "signed-out put denied\n"
      } else panic "unknown blob fixture request"
    }
  }
}
