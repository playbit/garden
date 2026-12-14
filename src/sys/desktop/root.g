-- The G root chooses the programs. Init holds the session grants and
-- can replace the display owner without replacing the clipboard.
type Services = rec
  source prog arr byte,
  operator prog gateway.Boot,
  secrets prog vault.Grant,
  clipboard prog clipboard.Grant,
  relay prog sys.gpu.Boot,
  home prog std.gateway.Boot

fn run source prog arr byte = {
  let ready, _ = endpoint int
  let shown, frames = channel int 1
  let services = Services { source, prog gateway.main, prog vault.main, prog clipboard.main, prog sys.gpu.main, prog home.main }
  try sendraw ready (encode services) shown
  assert try recv frames == 1
  try send ready 1
  for _ in frames { }
}
