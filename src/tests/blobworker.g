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
  var r = std.ap.Reader { deadline = clock () + sys.fs.transfer.TIMEOUT }
  var opened = sys.fs.blobs.pin request.id
  if opened.status != sys.fs.blobs.Ok then return opened.status
  let size = load int opened.pin.descriptor 8
  if size > sys.fs.transfer.MAX || !sys.fs.transfer.beginput stream opened.pin r.deadline then return sys.fs.blobs.Unavailable
  let answer = std.ap.readframe r stream
  if request.op == CHECKDENIAL then {
    assert answer.len == 1 && answer[0] == std.ap.DENIED
    return sys.fs.blobs.Ok
  }
  if sys.fs.transfer.retained answer request.id then {
    print "existing retained copy verified\n"
    return sys.fs.blobs.Ok
  }
  let pos = sys.fs.transfer.offset answer size
  if pos < 0 then return sys.fs.blobs.Unavailable
  print "upload starts at " pos "\n"
  if request.op == CUT then {
    assert pos == 0 && size > sys.fs.transfer.CHUNK
    try sys.fs.transfer.sendchunk stream opened.pin pos sys.fs.transfer.CHUNK r.deadline
    assert sys.fs.transfer.offset (std.ap.readframe r stream) size == sys.fs.transfer.CHUNK
    print "upload interrupted at " sys.fs.transfer.CHUNK "\n"
    return sys.fs.blobs.Unavailable
  }
  if sys.fs.transfer.finishput r stream opened.pin pos then sys.fs.blobs.Ok else sys.fs.blobs.Unavailable
}

fn run request ref Request -> sys.fs.blobs.Status = {
  if request.op == SEED then {
    blobs.large ()
    assert (sys.fs.blobs.pin request.id).status == sys.fs.blobs.Ok
    return sys.fs.blobs.Ok
  }
  if request.op == PIN then return (sys.fs.blobs.pin request.id).status
  if request.op == CHECK then {
    var opened = sys.fs.blobs.pin request.id
    if opened.status != sys.fs.blobs.Ok then return opened.status
    if load int opened.pin.descriptor 8 == 3 then {
      var body = arr 3 byte
      assert sys.fs.blobs.read opened.pin 0 body == sys.fs.blobs.Ok && sys.fs.blobs.same body "abc"
    } else assert blobs.readlarge request.id
    return sys.fs.blobs.Ok
  }
  if let tx = request.tx then if let rx = request.rx then {
    var stream = std.quic.Stream { tx, rx }
    if request.op == FETCH then return sys.fs.transfer.fetch stream request.id
    return upload request stream
  }
  sys.fs.blobs.Unavailable
}

fn main = {
  let out, inbox = endpoint Request
  for job in inbox {
    var request = job
    let status = run request
    try send request.reply status
  }
}
