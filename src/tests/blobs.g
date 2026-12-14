-- Four boots under tests/blobs.py cut power before and after seal.
const LARGE int = 2097152 + 17

const LARGE_ID str = "a8338792a6903e2f75642355ae9a30389101c1ed49e58190f6da4e52d2529a65"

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
  let deadline = monotime () + 60sec
  while monotime () < deadline { }
  panic "power cut missed"
}

fn fill dest view byte, pos int = { for i in 0..dest.len { dest[i] = byte ((pos + i) % 251) } }

fn large = {
  use sys.fs.blobs
  print "blobs: large seal begin\n"
  assert blobs.begin LARGE == blobs.Ok
  var buf = arr 4096 byte
  var off = 0
  while off < LARGE {
    let n = if LARGE - off < buf.len then LARGE - off else buf.len
    fill buf[0..n] off
    assert blobs.append buf[0..n] == blobs.Ok
    off = off + n
  }
  var sealed = blobs.seal 1 2
  assert sealed.status == blobs.Ok
  report "large" sealed.pin
  assert readlarge sealed.pin.id
}

fn readlarge id std.fs.Digest -> bool = {
  use sys.fs.blobs
  print "blobs: large read begin\n"
  var opened = blobs.pin id
  if opened.status == blobs.Unavailable then return false
  assert opened.status == blobs.Ok
  var buf = arr 4096 byte
  var off = 0
  while off < LARGE {
    let n = if LARGE - off < buf.len then LARGE - off else buf.len
    assert blobs.read opened.pin off buf[0..n] == blobs.Ok
    for i in 0..n { assert buf[i] == byte ((off + i) % 251) }
    off = off + n
  }
  print "blobs: multi-block read complete\n"
  mapped id
  true
}

-- The same record in place: its two blocks in this cell's windows, with no
-- copy, through the capability another cell would be sent.
fn mapped id std.fs.Digest = {
  let size, space = recordgrant id
  let logical = sys.fs.blobs.HEADER + LARGE
  assert size == logical || size == -logical
  let code, bytes = recordmap (try space) size
  assert code == 0 && bytes.len == LARGE
  for i in 0..LARGE / 4099 { assert bytes[i * 4099] == byte (i * 4099 % 251) }
  assert bytes[LARGE - 1] == byte ((LARGE - 1) % 251)
  let absent, nothing = recordgrant (sha256 "no such record")
  assert absent == -66
  if let _ = nothing then panic "a capability for an absent record"
  print "blobs: multi-block map complete\n"
}

-- Exercise both sides of the first manifest block and an absent index
-- block without hashing terabytes of holes. The record is opened again
-- by key on the next boot.
fn manifest created bool = {
  use sys.fs.blobs
  let key = sha256 "multi-block extent ID table"
  let boundary = (2097152 / 16 - 5) * blobs.EXTENT + blobs.HEADER
  let last = boundary + 2 * (2097152 / 16) * blobs.EXTENT
  if created then {
    assert recordedit 0 (boundary - 1) "ab" == 0
    assert recordedit 0 last "z" == 0
    assert recordadopt 0 (last + 1) == 0
    assert recordfinish key >= 0
  }
  var word = arr 2 byte
  assert recordread key (boundary - 1) word == last + 1 && blobs.same word "ab"
  assert recordread key (last - 1) word == last + 1 && word[0] == 0 && word[1] == 122
  assert recordread key (boundary + 131072 * blobs.EXTENT) word == last + 1 && word[0] == 0 && word[1] == 0
  let size, space = recordgrant key
  assert size == -(last + 1)
  let code, bytes = recordmap (try space) size
  assert code == -5 && bytes.len == 0
}

-- An extent record whose second extent was never written. A map reads the
-- manifest through a window before it meets the hole, and opens no extent.
-- Every refusal gives that window and the capability back, 300 times over.
fn gapped created bool = {
  use sys.fs.blobs
  let key = sha256 "extent record with a hole"
  let last = blobs.HEADER + 2 * blobs.EXTENT
  if created then {
    assert recordedit 0 blobs.HEADER "a" == 0
    assert recordedit 0 last "z" == 0
    assert recordadopt 0 (last + 1) == 0
    assert recordfinish key >= 0
  }
  var first = arr 1 byte
  assert recordread key blobs.HEADER first == last + 1 && first[0] == 97
  for _ in 0..300 {
    let size, space = recordgrant key
    assert size == -(last + 1)
    let code, bytes = recordmap (try space) size
    assert code == -66 && bytes.len == 0
  }
}

-- An extent record with blocks that were never written inside its two
-- written extents. It maps, after gapped's refusals, and the blocks nothing
-- wrote read as zeros.
fn sparse created bool = {
  use sys.fs.blobs
  let key = sha256 "extent record with unwritten blocks"
  let last = blobs.HEADER + blobs.EXTENT
  if created then {
    assert recordedit 0 blobs.HEADER "a" == 0
    assert recordedit 0 last "z" == 0
    assert recordadopt 0 (last + 1) == 0
    assert recordfinish key >= 0
  }
  let size, space = recordgrant key
  assert size == -(last + 1)
  let code, bytes = recordmap (try space) size
  assert code == 0 && bytes.len == blobs.EXTENT + 1
  assert bytes[0] == 97 && bytes[blobs.EXTENT] == 122
  assert bytes[1] == 0 && bytes[3 * 2097152] == 0 && bytes[blobs.EXTENT - 65] == 0
}

fn limits pinned ref sys.fs.blobs.Pin = {
  use sys.fs.blobs
  var dest = arr 3 byte
  assert blobs.read pinned 9223372036854775807 dest == blobs.Bounds
  assert blobs.read pinned (-1) dest == blobs.Bounds
  assert blobs.read pinned 1 dest == blobs.Bounds
  for i in 0..2 {
    let size = if i == 0 then 3221225472 else 21474836480
    let info = std.fs.blobinfo size 1 2 (sha256 "")
    assert load int info 8 == size
    assert blobs.begin size == blobs.Ok
    assert blobs.discard () == blobs.Ok
  }
  assert blobs.begin (blobs.CAPACITY - blobs.HEADER + 1) == blobs.Full
  assert blobs.begin 9223372036854775807 == blobs.Full
  assert blobs.begin (-1) == blobs.Bounds
  assert blobs.begin 4 == blobs.Ok
  assert blobs.begin 0 == blobs.Busy
  assert blobs.append "abc" == blobs.Ok
  assert (blobs.seal 1 2).status == blobs.Bounds
  assert blobs.append "de" == blobs.Bounds
  assert blobs.discard () == blobs.Ok
  assert blobs.discard () == blobs.Bounds
  assert blobs.read pinned 0 dest == blobs.Ok
  assert blobs.same dest "abc"
}

-- Fill the disposable 256 MiB guest disk. This reaches the space commit's
-- disk reserve while staging individual 8 MiB bodies.
fn exhaust pinned ref sys.fs.blobs.Pin = {
  var buf = arr 4096 byte
  for i in 0..buf.len { buf[i] = byte (1 + i % 250) }
  let n = 8388608
  for attempt in 0..64 {
    use sys.fs.blobs
    var status = blobs.begin n
    assert status == blobs.Ok
    for _ in 0..n / buf.len {
      status = blobs.append buf
      if status == blobs.Full then break
      assert status == blobs.Ok
    }
    let complete = status == blobs.Ok
    if complete then status = (blobs.seal 0 attempt).status else assert blobs.discard () == blobs.Ok
    if status == blobs.Full then {
      assert (blobs.pin pinned.id).status == blobs.Ok
      assert blobs.begin 1 == blobs.Ok
      assert blobs.append "!" == blobs.Ok
      assert (blobs.seal 0 attempt).status == blobs.Ok
      let phase = if complete then "seal" else "grow"
      print "blobs: storage full on " phase " after " attempt " bodies, tiny retry durable\n"
      return
    }
    assert status == blobs.Ok
  }
  panic "expected device exhaustion"
}

-- Malformed imported records under their claimed descriptor IDs.
-- A manifest can carry a valid v1 header and still be truncated.
fn damage = {
  use sys.fs.blobs std.fs
  let d = fs.blobinfo 3 100 200 (sha256 "abc")
  let wrong = fs.blobinfo 3 100 201 (sha256 "abc")
  assert recordstage 67 == 0
  assert recordwrite 0 d == 0 && recordwrite 64 "axc" == 0
  assert recordfinish (sha256 d) >= 0
  assert (blobs.pin (sha256 d)).status == blobs.Integrity
  assert recordedit 0 blobs.HEADER "abc" == 0
  var phase = sys.fs.Idle
  let checked, retained = blobs.prepare 0 3 100 200 phase
  assert checked.status == blobs.Integrity && !retained
  assert recordadopt 0 0 == 0
  assert recordstage 66 == 0
  assert recordwrite 0 wrong == 0 && recordwrite 64 "ab" == 0
  assert recordfinish (sha256 wrong) >= 0
  assert (blobs.pin (sha256 wrong)).status == blobs.Integrity
  assert recordedit 0 0 wrong == 0 && recordedit 0 64 "ab" == 0
  assert recordadopt 0 66 == 0
  let short = fs.blobinfo 3 101 201 (sha256 "abc")
  assert recordwrite 0 short == 0
  assert recordfinish (sha256 short) >= 0
  assert (blobs.pin (sha256 short)).status == blobs.Integrity
  let different = sha256 "not this descriptor"
  assert recordstage 67 == 0
  assert recordwrite 0 d == 0 && recordwrite 64 "abc" == 0
  assert recordfinish different >= 0
  assert (blobs.pin different).status == blobs.Integrity
}

-- Repeated public put. Retire the cache copy between the verifier's two
-- hash steps. The incoming draft already has its own verified digest.
fn repeatput = {
  use sys.fs.blobs
  var id = arr 32 byte
  for attempt in 0..2 {
    assert recordedit 0 (blobs.HEADER + LARGE - 1) "z" == 0
    var checks = 0
    let prepared, present = blobs.preparestored 0 LARGE 0 0 true {
      checks = checks + 1
      if attempt == 1 && checks == 4 then assert recorddrop (blobs.cachekey id) >= 0
      true
    }
    assert prepared.status == blobs.Ok && !present
    if attempt == 0 then id = prepared.pin.id else assert checks == 4 && blobs.same id prepared.pin.id
    assert blobs.adopt 0 LARGE == blobs.Ok
    assert (blobs.install prepared.pin true).status == blobs.Ok
  }
  assert (blobs.verify (blobs.cachekey id) id).status == blobs.Ok
}

fn main = {
  use sys.fs.blobs std.fs
  print "blobs: archive open\n"
  let emptyid = sha256 (fs.blobinfo 0 0 0 (sha256 ""))
  let smallid = sha256 (fs.blobinfo 3 1 2 (sha256 "abc"))
  let largeid = digest LARGE_ID
  let empty = blobs.pin emptyid
  if empty.status == blobs.Unavailable then {
    assert blobs.begin 0 == blobs.Ok
    var result = blobs.seal 0 0
    assert result.status == blobs.Ok
    report "empty" result.pin
    assert blobs.begin 3 == blobs.Ok
    assert blobs.append "abc" == blobs.Ok
    assert (blobs.pin smallid).status == blobs.Unavailable
    print "blobs: staged before seal\n"
    stop ()
    return
  }
  assert empty.status == blobs.Ok
  print "blobs: small read begin\n"
  var small = blobs.pin smallid
  if small.status == blobs.Unavailable then {
    print "blobs: small seal begin\n"
    assert blobs.begin 3 == blobs.Ok
    assert blobs.append "a" == blobs.Ok
    assert blobs.append "bc" == blobs.Ok
    var result = blobs.seal 1 2
    assert result.status == blobs.Ok
    report "small" result.pin
    print "blobs: durable after seal\n"
    stop ()
    return
  }
  if small.status == blobs.Integrity then {
    assert (blobs.pin emptyid).status == blobs.Ok
    print "blobs: rejected damaged disk, earlier pin intact\n"
    return
  }
  assert small.status == blobs.Ok
  var bytes = arr 3 byte
  assert blobs.read small.pin 0 bytes == blobs.Ok
  assert blobs.same bytes "abc"
  print "blobs: small read complete\n"
  if readlarge largeid then {
    manifest false
    gapped false
    sparse false
    let payload = digest "597af32dac9b55da5b5868e0b37323166adc37c2663028a33019efbfdf07c643"
    for attempt in 0..64 {
      let recovery = sha256 (fs.blobinfo 1 0 attempt (sha256 "!"))
      if (blobs.pin recovery).status == blobs.Ok then {
        let failed = sha256 (fs.blobinfo 8388608 0 attempt payload)
        assert (blobs.pin failed).status == blobs.Unavailable
        print "blobs: reopened large and refused seal absent at " attempt "\n"
        return
      }
    }
    panic "missing post-exhaustion seal"
  }
  manifest true
  gapped true
  sparse true
  limits small.pin
  damage ()
  repeatput ()
  assert blobs.begin 3 == blobs.Ok
  assert blobs.append "abc" == blobs.Ok
  let same = blobs.seal 1 2
  assert same.status == blobs.Ok && blobs.same same.pin.id smallid
  assert blobs.begin 3 == blobs.Ok
  assert blobs.append "abc" == blobs.Ok
  var later = blobs.seal 1 3
  assert later.status == blobs.Ok && !blobs.same later.pin.id smallid
  report "later" later.pin
  large ()
  exhaust small.pin
  print "blobs: all local cases passed\n"
}
