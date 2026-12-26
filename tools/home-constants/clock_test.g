fn main = {
  use sys.home.clock
  let ask, requests = channel sys.home.document.Ask 1
  clock.link.asks = Some ask
  clock.link.now.file.file = 1
  for c in "const OFFSET_MINUTES int = -8 * 60\n" { push clock.link.now.text c }
  clock.adopt ()
  assert clock.offset == -480 && clock.expression
  clock.change 15
  assert !clock.link.busy && (try clock.draft) == -465
  clock.replace ()
  assert clock.link.busy
  let sent = try recv requests
  assert std.ap.equal sent.text "const OFFSET_MINUTES int = -465\n"
  print "clock control: ok\n"
}
