-- Named plain-KV owner. Its caller retains the account and upload journal.
type Request = rec
  op byte,
  id std.fs.Digest,
  tx opt wchan arr byte,
  rx opt rchan arr byte,
  reply wchan sys.fs.blobs.Status

const SEED byte = 1
const PIN byte = 2
const UPLOAD byte = 3
const CUT byte = 4
const FETCH byte = 5
const CHECK byte = 6
const CHECKDENIAL byte = 7

fn upload request ref Request, stream ref std.quic.Stream -> sys.fs.blobs.Status = {
  use sys.fs sys.fs.transfer sys.fs.blobs std.ap
  var r = ap.Reader { deadline = monotime () + transfer.TIMEOUT }
  var opened = blobs.pin request.id
  if opened.status != blobs.Ok then return opened.status
  let size = load int opened.pin.descriptor 8
  if size > transfer.MAX || !transfer.beginput stream opened.pin r.deadline then return blobs.Unavailable
  let answer = ap.readframe r stream
  if request.op == CHECKDENIAL then {
    assert answer.len == 1 && answer[0] == ap.DENIED
    return blobs.Ok
  }
  if transfer.retained answer request.id then {
    print "existing retained copy verified\n"
    return blobs.Ok
  }
  let pos = transfer.offset answer size
  if pos < 0 then return blobs.Unavailable
  print "upload starts at " pos "\n"
  if request.op == CUT then {
    assert pos == 0 && size > transfer.CHUNK
    try transfer.sendchunk stream opened.pin pos transfer.CHUNK r.deadline
    assert transfer.offset (ap.readframe r stream) size == transfer.CHUNK
    print "upload interrupted at " transfer.CHUNK "\n"
    return blobs.Unavailable
  }
  if transfer.finishput r stream opened.pin pos then blobs.Ok else blobs.Unavailable
}

fn run request ref Request -> sys.fs.blobs.Status = {
  use sys.fs
  if request.op == SEED then {
    blobs.large ()
    assert (fs.blobs.pin request.id).status == fs.blobs.Ok
    return fs.blobs.Ok
  }
  if request.op == PIN then return (fs.blobs.pin request.id).status
  if request.op == CHECK then {
    var opened = fs.blobs.pin request.id
    if opened.status != fs.blobs.Ok then return opened.status
    if load int opened.pin.descriptor 8 == 3 then {
      var body = arr 3 byte
      assert fs.blobs.read opened.pin 0 body == fs.blobs.Ok && fs.blobs.same body "abc"
    } else assert blobs.readlarge request.id
    return fs.blobs.Ok
  }
  if let tx = request.tx then if let rx = request.rx then {
    var stream = std.quic.Stream { tx, rx }
    if request.op == FETCH then return fs.transfer.fetch stream request.id
    return upload request stream
  }
  fs.blobs.Unavailable
}

fn main = {
  let out, inbox = endpoint Request
  for job in inbox {
    var request = job
    let status = run request
    try send request.reply status
  }
}
