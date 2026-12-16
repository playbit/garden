-- A raw reader remains independent of the service openers.
fn main inbox rchan int = {
  assert try recv inbox == 73
  print "vault fixture raw reader kept its channel\n"
}
