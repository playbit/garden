-- tests.spoil: stands where the AP client does, so in its compartment of
-- the vault, and leaves there an identity that does not read and a key
-- under each account-key name, as an abandoned attempt beside an earlier
-- credential would. The AP client booted next at the same path must
-- forget the keys and take an enrollment. The cell ends once its puts are
-- stored.
--   python3 tools/sharing/test-vault.py --host "$(ipconfig getifaddr en0)"
-- run: spoil: the identity does not read

fn main = {
  use std.vault sys.ap
  let _, input = endpoint ap.Boot
  let _ = try recv input
  var compartment = try recv input
  let tovault = compartment.tovault
  let fromvault = compartment.vault
  var v = vault.link (try tovault) (try fromvault)
  for slot in 1..std.account.KEYSLOTS + 1 {
    assert vault.keep v (std.account.keyname (byte slot)) "an abandoned key" vault.Derives == vault.Ok
  }
  assert vault.put v ap.account.IDENTITY "not an identity" == vault.Ok
  print "spoil: the identity does not read\n"
}
