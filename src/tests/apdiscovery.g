-- Discovery uses the AP profile store, independently of blob record tests.
fn main = {
  use sys.ap
  trim ap.readbases
  var p = ap.Profile { blobport = 443, namesize = 1 }
  p.name[0] = 97
  let old = ap.discoverystart ()
  let new = ap.discoverystart ()
  assert ap.rememberbase p new "https://new.test"
  assert !ap.rememberbase p old "https://old.test"
  assert !ap.rememberbase p (ap.discoverystart ()) "invalid"
  assert std.ap.equal (ap.cachedbase p) "https://new.test"
  let pending = ap.discoverystart ()
  ap.retirediscovery ()
  assert !ap.rememberbase p pending "https://obsolete.test"
  p.ip[0] = 1
  assert std.ap.equal (ap.cachedbase p) "https://new.test"
  p.name[0] = 98
  assert (ap.cachedbase p).len == 0
  assert ap.rememberbase p (ap.discoverystart ()) "https://other.test"
  p.name[0] = 97
  assert std.ap.equal (ap.cachedbase p) "https://new.test"
  print "AP discovery accepts only current verified replies\n"
}
