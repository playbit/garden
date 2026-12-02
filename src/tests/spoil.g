-- tests.spoil: stands where the AP client does, so in its compartment of
-- the vault, and leaves an identity there that does not read. The AP
-- client booted next at the same path must take an enrollment over it.
--   python3 tools/sharing/test-vault.py --host "$(ipconfig getifaddr en0)"
-- run: spoil: the identity does not read

-- The grants stay held until the harness halts the Garden.
fn main = {
  let _, input = endpoint sys.ap.Boot
  var service = try recv input
  var compartment = try recv input
  let tovault = compartment.tovault
  let fromvault = compartment.vault
  var v = std.vault.link (try tovault) (try fromvault)
  assert std.vault.put v sys.ap.account.IDENTITY "not an identity" == std.vault.Ok
  print "spoil: the identity does not read\n"
  if let _ = service.profile then { for _ in input { } }
}
