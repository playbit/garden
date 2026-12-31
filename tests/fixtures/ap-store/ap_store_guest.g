-- Same grants and main loop as sys.ap, with an ordinary C fixture as KVR
-- and a local selection for the disposable Alice account.
fn main input rchan sys.ap.Boot = {
  var boot = try recv input
  var compartment = try recv input
  let writer, inbox = channel arr byte 4
  var tx = writer
  let fixture = try decode prog rchan arr byte (sha256 "garden.fixture.apstorekvr.v1")
  let _ = try spawn prog fixture inbox
  closedcontrol ()
  let selectstore, selections = channel arr byte 1
  let hold, idle = channel bool
  let _ = try spawn cell owner selectstore idle
  compartment.out = Some tx
  compartment.inbox = Some selections
  withupload boot compartment input
  let _ = send hold true
}

-- Closing the control reader before the first Pair is permanent. Releasing
-- the reader before signalling ready makes the order independent of timing.
fn closecontrol reader rchan arr byte, signal wchan bool = {
  drop reader
  assert send signal true
}

fn closedcontrol = {
  use sys.ap.store
  let control, reader = channel arr byte
  let signal, ready = channel bool
  let _ = try spawn cell closecontrol reader signal
  assert try recv ready
  var departing = store.Binding { control = Some (clone control), paired = true, generation = 1 }
  var binding = store.Binding { control = Some control }
  var id = arr 16 byte
  id[0] = 1
  assert !store.bind binding 1 (arr 16 byte) id && binding.closed
  assert !store.bind departing 1 id (arr 16 byte) && departing.closed
}

-- This fixture owner can be stopped independently while both QUIC and the
-- AP client stay up. Losing its writer withdraws the local store selection.
fn owner selectstore wchan arr byte, idle rchan bool = {
  var id = arr 16 byte
  for i in 0..16 { id[i] = byte (16 + i) }
  let choice = std.account.Selection { 1, std.account.storeid id }
  assert send selectstore (encode choice)
  let _ = recv idle
}

-- The harness starts a PUT and later resets it while both memberships are live.
-- Forward the development agent's other setup records to the AP client.
fn fixtureprofile input rchan arr byte, profiles wchan arr byte, steps wchan bool = {
  loop {
    let record = try recv input
    if record.len == 2 && record[0] == 255 && record[1] == 254 then {
      if !send steps true then return
    } else if !send profiles record then return
  }
}

fn stalledput dest wchan sys.fs.transfer.Open, commands rchan bool = {
  use sys.fs std.quic
  let _ = try recv commands
  let reply, result = channel fs.transfer.Offer
  let release, done = channel bool
  try send dest fs.transfer.Open { upload = true, reply = reply, done = done }
  var offer = try recv result
  assert offer.status == fs.blobs.Ok
  let tx = offer.tx
  let rx = offer.rx
  var s = quic.Stream { try tx, try rx }
  let descriptor = std.fs.blobinfo 1 0 0 (sha256 "x")
  -- The first bytes the granted writer supplies are the ID and descriptor.
  -- Receiving OFFSET proves the AP already wrote the PUT header.
  var body = arr 96 byte
  store body 0 (sha256 descriptor)
  store body 32 descriptor
  assert std.ap.writebytes s body
  var r = std.ap.Reader { idle = fs.transfer.TIMEOUT }
  assert fs.transfer.offset (std.ap.readframe r s) 1 == 0
  print "fixture PUT waiting at offset zero\n"
  let _ = try recv commands
  assert quic.reset s == quic.Ok
  try send release true
  print "fixture PUT reset\n"
}

-- One conversation with a named service beside the discovery, Source, store
-- and upload streams. Only the end of its admission may end it.
fn converse = {
  use std.service std.ap
  while !sys.ap.serving || !sys.ap.active.enrolled { std.time.sleep 100ms }
  var number = 0
  loop {
    let version = sys.ap.epoch
    let door, talk = sys.ap.service.open "fixture.echo/1"
    if door == service.Unsupported then return
    if let opened = talk then {
      var c = opened
      var count = 0
      var worst = 0ns
      print "fixture service " number " opened\n"
      loop {
        let sent = encode count
        let start = monotime ()
        c.reader.deadline = start + 10sec
        var got = arr 8 byte
        if !ap.writebytes c.stream sent || !ap.take c.reader c.stream got then break
        assert ap.equal got sent
        count = count + 1
        let took = monotime () - start
        if took > worst then worst = took
        if count % 100 == 0 then print "fixture service " number " echoed " count ", slowest " (int (worst / 1us)) " us\n"
        std.time.sleep 20ms
      }
      print "fixture service " number " ended after " count (if version == sys.ap.epoch then " under its account\n" else " with its account\n")
      number = number + 1
    }
    std.time.sleep 250ms
  }
}

fn withupload boot ref sys.ap.Boot, compartment ref sys.ap.Boot, input rchan sys.ap.Boot = {
  let incoming = boot.profile
  let profiles, records = channel arr byte
  let steps, commands = channel bool
  let uploader, requests = channel sys.fs.transfer.Open
  let _ = spawn coro fixtureprofile (try incoming) profiles steps
  let _ = spawn coro stalledput uploader commands
  let _ = spawn coro converse ()
  boot.profile = Some records
  boot.blobs = Some requests
  sys.ap.run boot compartment input
}
