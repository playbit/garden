-- tests.vault_end: the vault's own code in a cell that ends badly when its
-- unlock source says so. Init stops no role's cell for the gateway, so
-- the end of the vault's cell has to come from inside it. A record of
-- kind 255 on the vault port is the word. The fixture uses the instance's
-- recorded vault data label, just as the ordinary vault does.
--   python3 tools/sharing/test-vault.py --host "$(ipconfig getifaddr en0)"
-- run: vault_end: ended on its unlock source's word

fn watch port rchan arr byte, inner wchan arr byte -> int = {
  for chunk in port {
    if chunk.len >= 3 && chunk[2] == 255 then panic "vault_end: ended on its unlock source's word\n"
    if !send inner chunk then break
  }
  0
}

fn main boot rchan sys.vault.Grant = {
  let opening, waiting = channel bool
  var source = try recv boot
  let tx = source.tx
  let rx = source.rx
  let inner, forwarded = channel arr byte 4
  sys.vault.gate = Some opening
  sys.vault.hostreader = Some (spawn coro sys.vault.host forwarded (try tx))
  let _ = spawn coro watch (try rx) inner
  sys.vault.grants boot waiting
}
