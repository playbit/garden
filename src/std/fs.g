-- Canonical unencrypted blob descriptor, independent of its local placement.
type Digest = arr 32 byte

type BlobInfo = arr 64 byte

fn blobinfo length int, created int, modified int, payload Digest -> BlobInfo = {
  assert length >= 0
  var d = arr 64 byte
  for i in 0..8 { d[i] = "GRDNBLB1"[i] }
  store d 8 length
  store d 16 created
  store d 24 modified
  store d 32 payload
  d
}
