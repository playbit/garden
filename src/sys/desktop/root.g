-- Init prepares each Home's grants. Spawn under the same name on every
-- start so the conversation store belongs to #system's child "home".
type Services = rec
  source prog arr byte,
  operator prog gateway.Boot,
  secrets prog vault.Grant,
  clipboard prog clipboard.Grant,
  relay prog sys.gpu.Boot

type Owner = rec running opt cell

-- Init requests a start with 2 and acknowledges first presentation with 1.
fn run source prog arr byte = {
  let ready, _ = endpoint int
  let reply, inbox = channel int 1
  let services = Services { source, prog gateway.main, prog vault.main, prog clipboard.main, prog sys.gpu.main }
  try sendraw ready (encode services) reply
  var owner = Owner { }
  for message in inbox {
    if message == 2 then {
      let offer, boot = channel rchan rchan std.gateway.Boot
      owner.running = Some (try spawn prog home.session boot)
      try sendraw ready (encode (int 2)) offer
    } else {
      assert message == 1
      try send ready 1
    }
  }
}
