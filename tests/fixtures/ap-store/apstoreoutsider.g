-- C signs in normally as Bob. Its test-only copy of the secret is enough
-- to seal a directed BYE; it is not a member of Alice's account.
fn outsider q ref std.quic.Service, v ref std.vault.Link, p ref sys.ap.Profile -> int = {
  use std.ap sys.ap.store std.quic
  let _, c = quic.connect q p.ip p.port p.name[0..p.namesize] ap.ALPN p.ca[0..p.casize]
  var conn = try c
  let _, opened = quic.firststream conn
  var s = try opened
  var r = ap.Reader { deadline = monotime () + 10sec }
  var state = ap.Session { envelope = ap.StoreEnvelope }
  var nonce = arr 32 byte
  assert ap.emailchallenge r s p.email nonce
  var proof = ap.AccountProof { }
  let signed = std.vault.accountproof v p.slot p.name[0..p.namesize] p.email ap.EmailLogin nonce proof
  assert signed && (ap.equal proof.account (arr 16 byte) || ap.equal proof.account p.account) && ap.writebytes s proof.frame && ap.signedin r s state == ap.Admitted && ap.equal state.account p.account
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
    } else if op == ap.ACCEPTED then print "fixture outsider directed BYE accepted\n" else assert op == ap.TOKEN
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
  let done = ap.provision std.quic.Service { clone q.out } (vault.share v) enrollment false
  assert done.status == vault.Ok && ap.active.enrolled
  let _ = outsider q v ap.active
}
