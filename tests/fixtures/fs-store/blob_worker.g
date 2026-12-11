-- Named plain-KV owner. Its caller retains the account and upload journal.
type Request = rec
  op byte,
  id std.fs.Digest,
  length int,
  header arr 256 byte,
  tx opt wchan arr byte,
  rx opt rchan arr byte,
  objects opt wchan sys.fs.transfer.Open,
  reply wchan sys.fs.blobs.Status

const SEED byte = 1
const PIN byte = 2
const UPLOAD byte = 3
const CUT byte = 4
const FETCH byte = 5
const CHECK byte = 6
const MODEL byte = 8
const PRIVATE_UPLOAD byte = 11
const PRIVATE_FETCH byte = 12
const PRIVATE_OFFLINE byte = 13

global verified sys.fs.blobs.Result

-- OFFSET and the provider's terminal reply may arrive in one stream read.
-- For a nonempty blob the buffered refusal must precede any payload write.
-- Opcode 0x38 was retired with the separate provider.
fn bufferederror = {
  use std.quic sys.fs sys.fs.blobs std.ap
  assert fs.transfer.terminal "8" == blobs.Integrity
  let commands, _ = channel arr byte 1
  let replies, inbox = channel arr byte 1
  assert send replies (encode quic.Header { quic.Read, quic.Again })
  var stream = quic.Stream { commands, inbox }
  var r = ap.Reader { begin = 13, end = 18 }
  store r.pending 13 (ap.header fs.transfer.FULL 0)
  assert fs.transfer.pollerror r stream false == blobs.Full && r.begin == r.end
  let commands2, _ = channel arr byte 2
  let replies2, inbox2 = channel arr byte 2
  var commits = quic.Stream { commands2, inbox2 }
  var pin = blobs.Pin { }
  assert send replies2 (encode quic.Header { quic.Write, quic.StreamReset })
  for attempt in 0..2 {
    store pin.descriptor 8 (attempt * 65537)
    r.begin = 13
    assert fs.transfer.finishput r commits pin 0 { pos dst => blobs.read pin pos dst } == blobs.Full
  }
  store pin.descriptor 8 (int 0)
  assert send replies2 (encode quic.Header { quic.Write, quic.Ok })
  var malformed = ap.Reader { end = 4 }
  assert fs.transfer.finishput malformed commits pin 0 { pos dst => blobs.read pin pos dst } == blobs.Integrity
}

-- The ordinary file client and service share this worker's named archive.
fn mounted inbox rchan std.fs.Attach = {
  var mount = sys.fs.Mount { root = inbox, first = 2, last = 100 }
  mount.filesystem[0] = 1
  mount.epoch[0] = 1
  sys.fs.run mount std.fs.Ok
}

fn model request ref Request = {
  use std.fs
  let tx, rx = channel fs.Attach 1
  let _ = spawn coro mounted rx
  var root = fs.Root { tx }
  var s = fs_client.connected root
  let file = fs_client.opened s "model.safetensors" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  let mem = try memcreate fs.WINDOW
  let bytes = try map mem
  for i in 0..fs.WINDOW { bytes[i] = byte (1 + i % 251) }
  for i in 0..request.header.len { bytes[i] = request.header[i] }
  var pos = 0
  while pos < request.length {
    let n = if request.length - pos < fs.WINDOW then request.length - pos else fs.WINDOW
    if pos > 0 then store bytes 0 pos
    let status, count = fs.writememory s file pos (clone mem) n
    assert status == fs.Ok && count == n
    if pos == 0 then for i in 0..request.header.len { bytes[i] = byte (1 + i % 251) }
    pos = pos + n
    if pos % 1073741824 == 0 then print "model wrote " pos "\n"
  }
  let info = fs_client.closeok s file fs.SYNC 1
  print "model sealed "
  blobs.hex info.descriptor
  print " "
  blobs.hex info.blob
  print "\n"
}

fn checkmodel opened ref sys.fs.blobs.Result = {
  use sys.fs
  let n = load int opened.pin.descriptor 8
  var bytes = arr 32 byte
  assert fs.blobs.read opened.pin 0 bytes == fs.blobs.Ok && load int bytes 0 == 248
  var ranges = arr 4 int
  ranges[0] = fs.blobs.EXTENT - 7
  ranges[1] = 4294967296 - 7
  ranges[2] = 4294967296 + 31
  ranges[3] = n - 32
  for start in ranges {
    if start + 32 <= n then {
      assert fs.blobs.read opened.pin start bytes == fs.blobs.Ok
      for i in 0..32 {
        let pos = start + i
        let k = pos % std.fs.WINDOW
        let expected = if k < 8 then byte (u64 (pos - k) >> u64 (8 * k) & 255) else byte (1 + k % 251)
        assert bytes[i] == expected
      }
    }
  }
  print "model fetched "
  blobs.hex opened.pin.descriptor
  print " "
  blobs.hex opened.pin.id
  print "\n"
}

fn upload request ref Request, stream ref std.quic.Stream -> sys.fs.blobs.Status = {
  use sys.fs.transfer sys.fs sys.fs.blobs std.ap
  var r = ap.Reader { idle = transfer.TIMEOUT }
  var opened = verified
  if opened.status != blobs.Ok || !blobs.same opened.pin.id request.id then return blobs.Unavailable
  let size = load int opened.pin.descriptor 8
  let answer = transfer.beginput r stream opened.pin
  if answer.len == 0 then return transfer.readfailure r
  if transfer.retained answer request.id then {
    print "existing retained copy verified\n"
    return blobs.Ok
  }
  let pos = transfer.offset answer size
  if pos < 0 then return transfer.terminal answer
  print "upload starts at " pos "\n"
  if request.op == CUT then {
    assert pos == 0 && size > transfer.CHUNK
    var cut = 65536
    if size > 16777216 + cut then cut = cut + 16777216
    let large = 4294967296 + 16777216
    if size > large then {
      let tail = size - large - 1
      cut = large + (if tail < 65536 then tail else 65536)
    }
    assert transfer.sendrange r stream pos cut { off dst => blobs.read opened.pin off dst } == blobs.Ok
    print "upload prefix sent " cut "\n"
    r.deadline = monotime () + transfer.TIMEOUT
    assert (ap.readframe r stream).len == 0
    print "upload interrupted at " cut "\n"
    return blobs.Unavailable
  }
  transfer.finishput r stream opened.pin pos { off dst => blobs.read opened.pin off dst }
}

fn run request ref Request -> sys.fs.blobs.Status = {
  use sys.fs
  if request.op == PRIVATE_UPLOAD || request.op == PRIVATE_FETCH || request.op == PRIVATE_OFFLINE then {
    if request.op == PRIVATE_UPLOAD then {
      let job = spawn coro private_blob.uploadjob fs.shared.Provider { request.objects }
      return try await job
    }
    let job = spawn coro private_blob.readjob request.id fs.shared.Provider { request.objects }
    return try await job
  }
  if request.op == MODEL then {
    model request
    return fs.blobs.Ok
  }
  if request.op == SEED then {
    blobs.large ()
    assert (fs.blobs.pin request.id).status == fs.blobs.Ok
    return fs.blobs.Ok
  }
  if request.op == PIN then {
    verified = fs.blobs.pin request.id
    return verified.status
  }
  if request.op == CHECK then {
    verified = fs.blobs.pin request.id
    var opened = verified
    if opened.status != fs.blobs.Ok then return opened.status
    if load int opened.pin.descriptor 8 == 3 then {
      var body = arr 3 byte
      assert fs.blobs.read opened.pin 0 body == fs.blobs.Ok && fs.blobs.same body "abc"
    } else if fs.blobs.same request.id (blobs.digest blobs.LARGE_ID) then {
      assert blobs.readlarge request.id
    } else if load int opened.pin.descriptor 8 > 0 then checkmodel opened
    return fs.blobs.Ok
  }
  if request.op == FETCH then {
    if let port = request.objects then return (fs.transfer.fetchlive (Some port) request.id "" false (-1) { true }).status
    return fs.blobs.Unavailable
  }
  if let tx = request.tx then if let rx = request.rx then {
    var stream = std.quic.Stream { tx, rx }
    return upload request stream
  }
  fs.blobs.Unavailable
}

fn main = {
  bufferederror ()
  let _, inbox = endpoint Request
  for job in inbox {
    var request = job
    let status = run request
    try send request.reply status
  }
}
