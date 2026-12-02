-- Two builds share the same persistent witness in the program's default store.
persist owner byte

fn marked -> bool = if let _ = std.start.envelope std.gateway.Boot then true else false

global initialgrant bool = marked ()

fn secret tag byte -> arr 16 byte = {
  var key = arr 16 byte
  for i in 0..16 { key[i] = tag + byte i }
  key
}

fn contents v ref std.vault.Link = {
  use std.vault
  let got, data = vault.get v "data"
  assert got == vault.Ok && data.len == 1 && data[0] == owner
  let hidden, _ = vault.get v "key"
  assert hidden == vault.Absent
  let usable, result = vault.derive v "key" "challenge"
  assert usable && std.ap.equal result (std.quic.crypto.hmac (secret owner) "challenge")
}

-- The key and data use 17 bytes. Fill exactly the remaining 4079.
fn quotas v ref std.vault.Link = {
  use std.vault std.ap
  var bytes = arr 1024 byte
  bytes[0] = 93
  for i in 0..4 {
    let name = encode (byte i)
    let n = if i == 3 then 1007 else 1024
    assert vault.put v name bytes[0..n] == vault.Ok
  }
  let last = encode (byte 3)
  assert vault.put v last bytes == vault.Full
  for i in 0..4 {
    let name = encode (byte i)
    let status, old = vault.get v name
    let n = if i == 3 then 1007 else 1024
    assert status == vault.Ok && ap.equal old bytes[0..n]
    assert vault.forget v name == vault.Ok
  }
  for i in 0..14 { assert vault.put v (encode (byte i)) "x" == vault.Ok }
  assert vault.put v "overflow" "x" == vault.Full
  contents v
  for i in 0..14 {
    let name = encode (byte i)
    let status, old = vault.get v name
    assert status == vault.Ok && ap.equal old "x"
    assert vault.forget v name == vault.Ok
  }
  print "vault fixture quotas passed\n"
}

fn exercise build byte = {
  use std.vault
  if let service = vault.open () then {
    assert initialgrant
    var v = service
    if let _ = vault.open () then panic "vault grant opened twice"
    if build == 1 then {
      if let _ = std.clipboard.open () then print "vault fixture opened clipboard second\n"
    }
    if owner == 0 then {
      let data, _ = vault.get v "data"
      let key = vault.outcome v (vault.submit v vault.Derive vault.Plain "key" "" "challenge" "")
      assert data == vault.Absent && key == vault.Absent
      assert vault.put v "data" (encode build) == vault.Ok
      assert vault.keep v "key" (secret build) vault.Derives == vault.Ok
      owner = build
      commit owner
      if build == 1 then quotas v
      print "vault fixture fresh " (int owner) "\n"
    }
    assert vault.outcome v (vault.submit v vault.Deposit vault.Plain "deposit" "" (secret build) "") == vault.Invalid
    assert vault.outcome v (vault.submit v vault.Reset vault.Plain "" "" "" "") == vault.Invalid
    contents v
    print "vault fixture build " (int build) " reads owner " (int owner) "\n"
    let _ = recv v.inbox
  } else if initialgrant then {
    let _ = try std.clipboard.open ()
    print "vault fixture has clipboard only\n"
  } else print "vault fixture has no grant\n"
}
