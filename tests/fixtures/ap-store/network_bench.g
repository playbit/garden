-- Timed separately from connection setup and key expansion. Use the final
-- count to include local delivery, and keep the cipher results observable.
fn consume rx rchan std.scene.Msg, done wchan int = {
  for i in 0..4096 {
    let bytes = try recv rx
    assert bytes.len == 4000 && load int bytes 0 == i
  }
  try send done 4096
}

fn main = {
  use std.quic.crypto
  var data = arr 4000 byte
  for i in 0..4000 { data[i] = byte (i % 251) }
  let tx, rx = channel std.scene.Msg 4
  let reply, done = channel int 1
  let worker = try spawn cell consume rx reply
  let start = monotime ()
  for i in 0..4096 {
    store data 0 i
    try send tx (copy data[0..4000])
  }
  assert try recv done == 4096
  print "direct 4096x4000 " (int ((monotime () - start) / 1us)) " us\n"
  drop worker
  let key = arr 16 byte
  let iv = arr 12 byte
  let header = arr 16 byte
  let rounds = crypto.schedule key
  var packet = arr 1216 byte
  let q = monotime ()
  for i in 1..257 {
    assert crypto.gcmseal rounds iv (u64 i) header packet
    assert crypto.gcmopen rounds iv (u64 i) header packet
  }
  print "QUIC seal+open 256x1200 " (int ((monotime () - q) / 1us)) " us\n"
  var keys = std.ap.key std.ap.LinkEnvelope (arr 32 byte) key
  let aad = arr 97 byte
  var body = arr 4016 byte
  let begin = monotime ()
  for i in 1..65 {
    assert std.ap.crypto.seal keys (u64 i) aad body
    assert std.ap.crypto.open keys (u64 i) aad body
  }
  print "AP seal+open 64x4000 " (int ((monotime () - begin) / 1us)) " us\n"
  var g = std.ap.crypto.start keys aad
  let a = monotime ()
  for i in 1..129 {
    std.ap.crypto.crypt keys (u64 (i + 64)) 0 data
  }
  print "AP AES-CTR 128x4000 " (int ((monotime () - a) / 1us)) " us " (int data[42]) "\n"
  let b = monotime ()
  for _ in 0..128 {
    g.y = crypto.absorb g.y g.h data
  }
  print "AP GHASH 128x4000 " (int ((monotime () - b) / 1us)) " us " (int (g.y.hi & 255)) "\n"
}
