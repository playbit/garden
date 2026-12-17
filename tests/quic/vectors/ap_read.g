-- A cold signed-out read uses only the configured HTTP/3 origin.
fn countdials requests rchan std.quic.Request -> int = {
  var count = 0
  for request in requests {
    assert std.ap.equal request.body[int request.namesize..int request.namesize + int request.alpnsize] "h3"
    count = count + 1
    assert send request.reply std.quic.ConnOffer { head = std.quic.Header { std.quic.Connect, std.quic.Lost } }
  }
  count
}

-- The owner can retire an idle connection between two reads.
fn retired commands rchan std.http3.peer.Command, ready wchan bool -> bool = {
  drop commands
  send ready true
}

fn dials p ref sys.ap.Profile, base str, stale bool -> int = {
  let out, requests = channel std.quic.Request
  let counted = spawn coro countdials requests
  var service = std.quic.Service { out }
  let reply, _ = channel sys.fs.transfer.Offer
  let _, done = channel bool
  var open = sys.fs.transfer.Open { reply = reply, done = done }
  for b in base { push open.base b }
  var reads = sys.ap.Reads { }
  if stale then {
    let commands, inbox = channel std.http3.peer.Command 1
    let connection, _ = channel arr byte 1
    let ready, wait = channel bool
    let worker = spawn coro retired inbox ready
    assert try recv wait
    reads.session = Some (sys.ap.ReadSession { std.http3.peer.Completion { commands, connection }, worker })
  }
  assert !sys.ap.readobject service p open reads
  drop service
  try await counted
}

fn main = {
  use sys.ap
  var p = ap.Profile { port = 443, namesize = 1, casize = 1 }
  p.name[0] = 97
  assert dials p "" false == 0
  for b in "https://cdn.test/objects" { push p.readbase b }
  assert dials p "" false == 1 && dials p "https://cdn.test/objects" false == 1
  assert dials p "" true == 1
  assert dials p "https://cdn.test/other" true == 0
  httpstatuses ()
  httpbodies ()
  stoppedget ()
  print "ap_read: verified configured origin and HTTP response status\n"
}

-- A peer can finish a GET and stop reading the request before our send
-- completes. The receive side must still check the response and its FIN.
fn stoppedget = {
  use std.quic std.http3
  var origin = try http3.base "https://cdn.test/objects"
  for stop in 0..3 {
    let requests, _ = channel arr byte 5
    let replies, inbox = channel arr byte 5
    var s = quic.Stream { requests, inbox }
    for i in 0..stop + 1 {
      let op = if i < 2 then quic.Write else quic.Fin
      let status = if i == stop then quic.StreamReset else quic.Ok
      assert send replies (encode quic.Header { op, status })
    }
    var response = arr 13 byte
    store response 0 quic.Header { op = quic.WaitRead }
    let headers = quic_http3.decode "01030000d9" -- HEADERS, :status 200
    for i in 0..headers.len { response[8 + i] = headers[i] }
    assert send replies (copy response[0..response.len])
    assert send replies (encode quic.Header { quic.WaitRead, quic.Eof })
    assert http3.get s origin (arr 32 byte)
    var body = http3.Body { }
    var scratch = arr 1 byte
    assert http3.read body s scratch == 0
  }
}

-- Preload one HTTP/3 HEADERS frame and check the native object's status
-- before any error document reaches the filesystem.
fn httpresult fields str -> int = {
  let out, inbox = channel arr byte
  var s = std.quic.Stream { out, inbox }
  var body = std.http3.Body { }
  body.reader.pending[0] = 1
  body.reader.pending[1] = byte fields.len
  for i in 0..fields.len { body.reader.pending[2 + i] = fields[i] }
  body.reader.end = fields.len + 2
  var data = arr 1 byte
  std.http3.read body s data
}

-- Indexed 503 and 403, then literal 429 with gzip. The same encoding
-- on a successful object is invalid, as is out-of-range status 999.
fn httpstatuses = {
  var fields = arr 12 byte
  fields[2] = 220
  assert httpresult fields[0..3] == -3
  fields[2] = 255
  fields[3] = 5
  assert httpresult fields[0..4] == -3
  fields[2] = 95
  fields[3] = 10
  fields[4] = 3
  for i in 0..3 { fields[5 + i] = "429"[i] }
  fields[8] = 235
  assert httpresult fields[0..9] == -3
  for i in 0..3 { fields[5 + i] = "200"[i] }
  assert httpresult fields[0..9] == -2
  for i in 0..3 { fields[5 + i] = "999"[i] }
  assert httpresult fields[0..8] == -2
}

fn readanswer offered rchan sys.fs.transfer.Offer, size int -> sys.fs.blobs.Status = {
  var offer = try recv offered
  assert offer.status == sys.fs.blobs.Ok
  let body = offer.body
  var count = 0
  let result = sys.fs.transfer.receivebody (try body) size { pos bytes =>
    assert pos == 0 && std.ap.equal bytes "ab"
    count = count + bytes.len
    sys.fs.blobs.Ok
  }
  assert count == 2
  result
}

-- A 200 without Content-Length delivers a complete DATA frame ("ab"),
-- then the supplied prefix of the next frame and a QUIC terminal status.
fn httpbody suffix str, size int, end std.quic.Status, code ref u64, healthy bool -> sys.fs.blobs.Status = {
  use std.quic sys.fs
  let reply, offered = channel fs.transfer.Offer
  let _, done = channel bool
  var open = fs.transfer.Open { reply = reply, done = done, size = size }
  let reader = spawn coro readanswer offered size
  let commands, _ = channel arr byte 2
  let replies, inbox = channel arr byte 2
  var s = quic.Stream { commands, inbox }
  var frame = arr 32 byte
  store frame 0 quic.Header { op = quic.WaitRead }
  let prefix = quic_http3.decode "01030000d900026162"
  for i in 0..prefix.len { frame[8 + i] = prefix[i] }
  for i in 0..suffix.len { frame[17 + i] = suffix[i] }
  assert send replies (copy frame[0..17 + suffix.len])
  assert send replies (encode quic.Header { quic.WaitRead, end })
  let completed, finish = channel std.http3.peer.Command 1
  let result, actual = channel u64 1
  let peer = spawn coro complete finish result healthy
  let endinput, command = channel arr byte 2
  let outcome = std.http3.peer.Completion { completed, endinput }
  var reads = sys.ap.Reads { }
  assert sys.ap.sendbody open s (buffer 1024 byte) (sys.ap.ReadSession { outcome, peer }) reads
  if suffix.len == 0 && size == 2 && end == quic.Eof then assert std.ap.equal (try recv command) (encode quic.Header { op = quic.Interrupt })
  assert std.ap.equal (try recv command) (encode quic.Header { op = quic.Drain })
  code = try recv actual
  try await reader
}

fn complete finish rchan std.http3.peer.Command, result wchan u64, healthy bool -> bool = {
    var cmd = try recv finish
    if let reply = cmd.check then {
      assert send reply false
      cmd = try recv finish
    }
    assert send result cmd.code
    healthy
}

fn httpbodies = {
  use std.quic sys.fs.blobs
  var tails = arr 8 str
  tails[0] = ""       -- complete response
  tails[1] = ""       -- complete frame, short response
  tails[2] = "40"     -- incomplete type
  tails[3] = "00"     -- absent length
  tails[4] = "0040"   -- incomplete length
  tails[5] = "000263" -- partial DATA
  tails[6] = "010200" -- partial trailing HEADERS
  tails[7] = "210200" -- partial extension frame
  for i in 0..tails.len {
    let bytes = quic_http3.decode tails[i]
    for j in 0..2 {
      let end = if j == 0 then quic.Eof else quic.StreamReset
      var code = u64 0
      let status = httpbody bytes (if i == 0 then 2 else 4) end code true
      assert code == (if i >= 2 && j == 0 then u64 0x106 else u64 0x100)
      assert status == (if j != 0 then blobs.Unavailable else if i == 0 then blobs.Ok else blobs.Integrity)
    }
  }
  -- Response bytes and FIN are ready as the connection owner observes the
  -- critical stream close. The filesystem must never commit that response.
  var finishcode = u64 0
  assert httpbody "" 2 quic.Eof finishcode false == blobs.Unavailable
  -- A malformed field section, invalid QPACK reference, prohibited frame
  -- and unsolicited push each carry their own wire error. A descriptor
  -- length mismatch alone carries no peer protocol error.
  var bad = arr 5 str
  bad[0] = "01030000c0"
  bad[1] = "01030100d9"
  bad[2] = "0200"
  bad[3] = "050100"
  bad[4] = "010200000000"
  var errors = arr 5 u64
  errors[0] = 0x10e
  errors[1] = 0x200
  errors[2] = 0x105
  errors[3] = 0x108
  errors[4] = 0x105
  for i in 0..bad.len {
      var code = u64 0
      assert httpbody (quic_http3.decode bad[i]) 2 quic.Eof code true == blobs.Integrity
      assert code == errors[i]
  }

}
