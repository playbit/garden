-- C signs in normally as Bob. Its test-only copy of the secret is enough
-- to seal a directed BYE; it is not a member of Alice's account.
fn outsider -> int = {
  use std.ap sys.ap.store std.quic
  var s = try sys.ap.link.openstream ()
  var r = ap.Reader { }
  var state = ap.Session { envelope = ap.StoreEnvelope }
  var seed = arr 16 byte
  var id = arr 16 byte
  for i in 0..16 {
    seed[i] = byte i
    id[i] = byte (16 + i)
  }
  state.root = quic.crypto.hmac seed (store.context (std.account.storeid id))
  state.room = store.topic state.root
  assert ap.writeframe s ap.JOIN state.room && ap.snapshot r s state
  print "fixture outsider joined\n"
  loop {
    let n, op = ap.prefix r s
    assert op != ap.MESSAGE
    var f = ap.control r s n op
    assert f.len != 0
    if op == ap.PRESENCE then {
      assert ap.presence state f
      if f[65] == 1 && state.seq == 0 then {
        var bye = arr 8 byte
        bye[0] = 8
        bye[4] = 6
        assert sys.ap.transmit state s sys.ap.epoch f[33..49] bye
      }
    } else if op == ap.ACCEPTED then print "fixture outsider directed BYE accepted\n" else assert false
  }
  0
}

fn main = {
  use sys.ap std.vault
  let _, channelin = endpoint ap.Boot
  var boot = try recv channelin
  var compartment = try recv channelin
  let service = boot.service
  let records = boot.profile
  let tovault = compartment.tovault
  let fromvault = compartment.vault
  var q = std.quic.Service { try service }
  var v = vault.link (try tovault) (try fromvault)
  let profiles = try records
  var record = try recv profiles
  while record.len == 0 { record = try recv profiles }
  var enrollment = ap.Enrollment { }
  ap.active = try ap.profile record enrollment
  let owner = ap.link.start q v
  let done = ap.provision (vault.share v) enrollment false
  assert done.status == vault.Ok && ap.active.enrolled
  ap.serving = true
  let _ = outsider ()
  drop owner
}
