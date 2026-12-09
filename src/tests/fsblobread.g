-- tests.fsblobread: the read-back of a blob put with garden fs put
-- (docs/running.md, "A file of the Mac's in the filesystem"). Init's payload
-- grant, fsclient= with fspayload=<Blob ID>, selects the blob, and sys.fs
-- verified its whole payload against the descriptor's SHA-256 before the
-- grant. This reads it whole in 2 MiB ranges with std.fs.maprange, as the
-- llm cell reads a model's weights, and prints the descriptor's length and
-- payload SHA-256, the SHA-256 of the ranges' SHA-256s in order, which
-- tools/fs-ranges.py computes from the file on the Mac, and the rates. The
-- first range waits for what is left of the grant's verification, so the
-- rates are of the ranges after it.
-- run: fs: blob of <bytes> bytes, payload sha256 <64 hex>, times <created> <modified>
-- run: fs: first range in <ms> ms
-- run: fs: read <bytes> bytes in <n> ranges; after the first, <ms> ms, <MB/s> MB/s; mapping <ms> ms, <MB/s> MB/s
-- run: fs: ranges sha256 <64 hex>
global window arr std.fs.WINDOW byte

fn main = {
  use std.fs
  let _, boot = endpoint fs.Session
  var s = try recv boot
  var digests = buffer byte
  var length = -1
  var offset = 0
  var ranges = 0
  var mapping = 0ns
  var start = monotime ()
  var first = 0
  loop {
    let before = monotime ()
    var r = fs.maprange (ref s) (fs.any ()) offset fs.WINDOW
    let after = monotime ()
    assert r.status == fs.Ok
    if length < 0 then {
      length = load int r.info.descriptor 8
      first = r.count
      start = after
      print "fs: blob of " length " bytes, payload sha256 "
      blobs.hex r.info.descriptor[32..64]
      print ", times " (load int r.info.descriptor 16) " " (load int r.info.descriptor 24) "\n"
      print "fs: first range in " ((after - before) / 1ms) " ms\n"
    } else mapping = mapping + (after - before)
    if r.count == 0 then break
    if let m = r.memory then {
      var p = 0
      while p < r.count {
        let end = if r.count - p < sys.fs.blobs.CHUNK then r.count else p + sys.fs.blobs.CHUNK
        assert memread m p window[p..end]
        p = end
      }
    } else panic "a range with no Memory"
    for b in sha256 window[0..r.count] { push digests b }
    offset = offset + r.count
    ranges = ranges + 1
  }
  let total = monotime () - start
  assert offset == length
  let rest = offset - first
  print "fs: read " offset " bytes in " ranges " ranges; after the first, " (total / 1ms) " ms, " (rest / (total / 1us + 1)) " MB/s; mapping " (mapping / 1ms) " ms, " (rest / (mapping / 1us + 1)) " MB/s\n"
  print "fs: ranges sha256 "
  blobs.hex (sha256 digests[0..digests.len])
  print "\n"
}
