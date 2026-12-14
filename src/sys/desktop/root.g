-- Init prepares each Home's grants. Spawn under the same name on every
-- start so the conversation store belongs to #system's child "home".
type Services = rec
  source prog arr byte,
  operator prog gateway.Boot,
  secrets prog vault.Grant,
  clipboard prog clipboard.Grant,
  relay prog sys.gpu.Boot

type Owner = rec running opt cell

-- A boot reader starts Home. None acknowledges its first presentation.
fn run source prog arr byte = {
  let ready, _ = endpoint int
  let reply, inbox = channel opt rchan rchan std.gateway.Boot 1
  let services = Services { source, prog gateway.main, prog vault.main, prog clipboard.main, prog sys.gpu.main }
  try sendraw ready (encode services) reply
  var owner = Owner { }
  for message in inbox {
    if let boot = message then {
      owner.running = Some (try spawn prog home.session boot)
      try send ready 2
    } else {
      try send ready 1
    }
  }
}
