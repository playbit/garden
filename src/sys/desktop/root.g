-- Init prepares each Home's grants. Spawn under the same name on every
-- start so the conversation store belongs to #system's child "home".
type Services = rec
  source arr 32 byte,
  operator prog rchan gateway.Boot,
  secrets prog rchan vault.Grant,
  clipboard prog cap Mailbox,
  relay prog rchan sys.gpu.Boot

-- Startup ends when we receive init's presentation acknowledgement.
-- If completion wins, even a frame still in transit cannot enable a retry.
fn run ready wchan int, source arr 32 byte = {
  let reply, inbox = channel int 1
  let services = Services { source, prog gateway.main, prog vault.main, prog clipboard.main, prog sys.gpu.main }
  try sendraw ready (encode services) reply
  var first = true
  loop {
    let offer, boot = channel rchan rchan std.gateway.Boot
    let owner = try spawn prog home.session boot
    try sendraw ready (encode (int 2)) offer
    select {
      recv inbox shown => assert try shown == 1
      await owner _ => exit 1
    }
    if first then {
      try send ready 1
      first = false
    } else {
      print "desktop: replacement compositor presented its first frame\n"
    }
    let status = try await owner
    if status == 0 then return
    if status != std.cell.FAULTED then exit 1
  }
}
