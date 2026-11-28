-- Four boots under tests/blobs.py cut power before and after seal.
const LARGE int = 2097152 + 17

-- The read-only boot starts with just the published fixture IDs.
fn digest hex str -> std.fs.Digest = {
  assert hex.len == 64
  var id = arr 32 byte
  for i in 0..64 {
    let c = int hex[i]
    let nibble = if c >= 97 then c - 87 else c - 48
    id[i / 2] = byte (int id[i / 2] * 16 + nibble)
  }
  id
}

fn hex bytes str = {
  for b in bytes {
    printbyte "0123456789abcdef"[int b / 16]
    printbyte "0123456789abcdef"[int b % 16]
  }
  printflush ()
}

fn report label str, pinned ref sys.fs.blobs.Pin = {
  print "fixture " label " "
  hex pinned.descriptor
  print " "
  hex pinned.id
  print "\n"
}

fn stop = {
  let deadline = clock () + 60000000000
  while clock () < deadline { }
  panic "power cut missed"
}

fn fill dest view byte, pos int = { for i in 0..dest.len { dest[i] = byte ((pos + i) % 251) } }

fn large = {
  print "blobs: large seal begin\n"
  assert sys.fs.blobs.begin LARGE == sys.fs.blobs.Ok
  var buf = arr 4096 byte
  var off = 0
  while off < LARGE {
    let n = if LARGE - off < buf.len then LARGE - off else buf.len
    fill buf[0..n] off
    assert sys.fs.blobs.append buf[0..n] == sys.fs.blobs.Ok
    off = off + n
  }
  var sealed = sys.fs.blobs.seal 1 2
  assert sealed.status == sys.fs.blobs.Ok
  report "large" sealed.pin
  assert readlarge sealed.pin.id
}

fn readlarge id std.fs.Digest -> bool = {
  print "blobs: large read begin\n"
  var opened = sys.fs.blobs.pin id
  if opened.status == sys.fs.blobs.Unavailable then return false
  assert opened.status == sys.fs.blobs.Ok
  var buf = arr 4096 byte
  var off = 0
  while off < LARGE {
    let n = if LARGE - off < buf.len then LARGE - off else buf.len
    assert sys.fs.blobs.read opened.pin off buf[0..n] == sys.fs.blobs.Ok
    for i in 0..n { assert buf[i] == byte ((off + i) % 251) }
    off = off + n
  }
  print "blobs: multi-block read complete\n"
  true
}

fn limits pinned ref sys.fs.blobs.Pin = {
  var dest = arr 3 byte
  assert sys.fs.blobs.read pinned 9223372036854775807 dest == sys.fs.blobs.Bounds
  assert sys.fs.blobs.read pinned (-1) dest == sys.fs.blobs.Bounds
  assert sys.fs.blobs.read pinned 1 dest == sys.fs.blobs.Bounds
  for i in 0..2 {
    let size = if i == 0 then 3221225472 else 21474836480
    let info = std.fs.blobinfo size 1 2 (sha256 "")
    assert load int info 8 == size
    assert sys.fs.blobs.begin size == sys.fs.blobs.Full
  }
  assert sys.fs.blobs.begin 536870849 == sys.fs.blobs.Full
  assert sys.fs.blobs.begin 9223372036854775807 == sys.fs.blobs.Full
  assert sys.fs.blobs.begin (-1) == sys.fs.blobs.Bounds
  assert sys.fs.blobs.begin 4 == sys.fs.blobs.Ok
  assert sys.fs.blobs.begin 0 == sys.fs.blobs.Busy
  assert sys.fs.blobs.append "abc" == sys.fs.blobs.Ok
  assert (sys.fs.blobs.seal 1 2).status == sys.fs.blobs.Bounds
  assert sys.fs.blobs.append "de" == sys.fs.blobs.Bounds
  sys.fs.blobs.discard ()
  assert sys.fs.blobs.read pinned 0 dest == sys.fs.blobs.Ok
  assert sys.fs.blobs.same dest "abc"
}

-- Fill the disposable 256 MiB guest disk. This reaches the space commit's
-- disk reserve while staging individual 8 MiB bodies.
fn exhaust pinned ref sys.fs.blobs.Pin = {
  var buf = arr 4096 byte
  for i in 0..buf.len { buf[i] = byte (1 + i % 250) }
  let n = 8388608
  for attempt in 0..64 {
    let started = sys.fs.blobs.begin n
    if started != sys.fs.blobs.Ok then panic "expected space for staging"
    for i in 0..n / buf.len { assert sys.fs.blobs.append buf == sys.fs.blobs.Ok }
    let result = sys.fs.blobs.seal 0 attempt
    if result.status == sys.fs.blobs.Full then {
      assert (sys.fs.blobs.pin pinned.id).status == sys.fs.blobs.Ok
      assert sys.fs.blobs.begin 1 == sys.fs.blobs.Ok
      assert sys.fs.blobs.append "!" == sys.fs.blobs.Ok
      assert (sys.fs.blobs.seal 0 attempt).status == sys.fs.blobs.Ok
      print "blobs: storage full on seal after " attempt " bodies, tiny retry durable\n"
      return
    }
    assert result.status == sys.fs.blobs.Ok
  }
  panic "expected device exhaustion"
}

-- Malformed imported records under their claimed descriptor IDs.
fn damage = {
  let d = std.fs.blobinfo 3 100 200 (sha256 "abc")
  let wrong = std.fs.blobinfo 3 100 201 (sha256 "abc")
  assert recordstage 67 == 0
  assert recordwrite 0 d == 0 && recordwrite 64 "axc" == 0
  assert recordfinish (sha256 d) >= 0
  assert (sys.fs.blobs.pin (sha256 d)).status == sys.fs.blobs.Integrity
  assert recordstage 66 == 0
  assert recordwrite 0 wrong == 0 && recordwrite 64 "ab" == 0
  assert recordfinish (sha256 wrong) >= 0
  assert (sys.fs.blobs.pin (sha256 wrong)).status == sys.fs.blobs.Integrity
  let different = sha256 "not this descriptor"
  assert recordstage 67 == 0
  assert recordwrite 0 d == 0 && recordwrite 64 "abc" == 0
  assert recordfinish different >= 0
  assert (sys.fs.blobs.pin different).status == sys.fs.blobs.Integrity
}

fn main = {
  print "blobs: archive open\n"
  let emptyid = sha256 (std.fs.blobinfo 0 0 0 (sha256 ""))
  let smallid = sha256 (std.fs.blobinfo 3 1 2 (sha256 "abc"))
  let largeid = digest "a8338792a6903e2f75642355ae9a30389101c1ed49e58190f6da4e52d2529a65"
  let empty = sys.fs.blobs.pin emptyid
  if empty.status == sys.fs.blobs.Unavailable then {
    assert sys.fs.blobs.begin 0 == sys.fs.blobs.Ok
    var result = sys.fs.blobs.seal 0 0
    assert result.status == sys.fs.blobs.Ok
    report "empty" result.pin
    assert sys.fs.blobs.begin 3 == sys.fs.blobs.Ok
    assert sys.fs.blobs.append "abc" == sys.fs.blobs.Ok
    assert (sys.fs.blobs.pin smallid).status == sys.fs.blobs.Unavailable
    print "blobs: staged before seal\n"
    stop ()
    return
  }
  assert empty.status == sys.fs.blobs.Ok
  print "blobs: small read begin\n"
  var small = sys.fs.blobs.pin smallid
  if small.status == sys.fs.blobs.Unavailable then {
    print "blobs: small seal begin\n"
    assert sys.fs.blobs.begin 3 == sys.fs.blobs.Ok
    assert sys.fs.blobs.append "a" == sys.fs.blobs.Ok
    assert sys.fs.blobs.append "bc" == sys.fs.blobs.Ok
    var result = sys.fs.blobs.seal 1 2
    assert result.status == sys.fs.blobs.Ok
    report "small" result.pin
    print "blobs: durable after seal\n"
    stop ()
    return
  }
  if small.status == sys.fs.blobs.Integrity then {
    assert (sys.fs.blobs.pin emptyid).status == sys.fs.blobs.Ok
    print "blobs: rejected damaged disk, earlier pin intact\n"
    return
  }
  assert small.status == sys.fs.blobs.Ok
  var bytes = arr 3 byte
  assert sys.fs.blobs.read small.pin 0 bytes == sys.fs.blobs.Ok
  assert sys.fs.blobs.same bytes "abc"
  print "blobs: small read complete\n"
  if readlarge largeid then {
    let payload = digest "597af32dac9b55da5b5868e0b37323166adc37c2663028a33019efbfdf07c643"
    for attempt in 0..64 {
      let recovery = sha256 (std.fs.blobinfo 1 0 attempt (sha256 "!"))
      if (sys.fs.blobs.pin recovery).status == sys.fs.blobs.Ok then {
        let failed = sha256 (std.fs.blobinfo 8388608 0 attempt payload)
        assert (sys.fs.blobs.pin failed).status == sys.fs.blobs.Unavailable
        print "blobs: reopened large and refused seal absent at " attempt "\n"
        return
      }
    }
    panic "missing post-exhaustion seal"
  }
  limits small.pin
  damage ()
  assert sys.fs.blobs.begin 3 == sys.fs.blobs.Ok
  assert sys.fs.blobs.append "abc" == sys.fs.blobs.Ok
  let same = sys.fs.blobs.seal 1 2
  assert same.status == sys.fs.blobs.Ok && sys.fs.blobs.same same.pin.id smallid
  assert sys.fs.blobs.begin 3 == sys.fs.blobs.Ok
  assert sys.fs.blobs.append "abc" == sys.fs.blobs.Ok
  var later = sys.fs.blobs.seal 1 3
  assert later.status == sys.fs.blobs.Ok && !sys.fs.blobs.same later.pin.id smallid
  report "later" later.pin
  large ()
  exhaust small.pin
  print "blobs: all local cases passed\n"
}
