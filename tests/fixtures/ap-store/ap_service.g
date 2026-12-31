-- Named services on the account's own connection, in the real AP cell. The
-- harness picks each step with a two-byte profile record.
fn main input rchan sys.ap.Boot = {
  var boot = try recv input
  var compartment = try recv input
  let tovault = compartment.tovault
  let fromvault = compartment.vault
  var v = std.vault.link (try tovault) (try fromvault)
  let keeper = std.vault.share v
  compartment.tovault = Some (clone v.out)
  compartment.vault = Some (clone v.inbox)
  let incoming = boot.profile
  let profiles, records = channel arr byte
  let steps, commands = channel byte 8
  let _ = spawn coro split (try incoming) profiles steps
  boot.profile = Some records
  let door, requests = channel std.service.Open 1
  compartment.hosting = Some requests
  let _ = spawn coro follow keeper commands door
  sys.ap.run boot compartment input
}

fn split input rchan arr byte, profiles wchan arr byte, steps wchan byte = {
  for record in input {
    if record.len == 2 && record[0] == 255 then { try send steps record[1] } else if !send profiles record then return
  }
}

type Held = rec talk opt sys.ap.service.Talk, unread opt Ends

fn word answer std.service.Door -> str = match answer {
  std.service.Offline => "offline"
  std.service.Opened => "opened"
  std.service.Unavailable => "unavailable"
  std.service.Denied => "denied"
  std.service.Busy => "busy"
  std.service.Unsupported => "unsupported"
  std.service.Changed => "changed"
}

fn open name str -> sys.ap.service.Talk = {
  let answer, talk = sys.ap.service.open name
  if answer != std.service.Opened then print "service " name " " (word answer) "\n"
  try talk
}

fn refused name str, wanted std.service.Door = {
  let answer, talk = sys.ap.service.open name
  if answer != wanted then print "service " name " " (word answer) "\n"
  assert answer == wanted
  if let _ = talk then panic "refusal with a stream"
}

fn echo c ref sys.ap.service.Talk, seed int, size int = {
  var sent = arr 2048 byte
  for i in 0..size { sent[i] = byte ((seed + i) % 251) }
  assert std.ap.writebytes c.stream sent[0..size]
  var got = arr 2048 byte
  c.reader.deadline = monotime () + 10sec
  assert std.ap.take c.reader c.stream got[0..size]
  assert std.ap.equal sent[0..size] got[0..size]
}

-- A revocation can take the AP's whole validity period of a minute.
fn ended c ref sys.ap.service.Talk -> std.quic.Status = {
  var more = arr 1 byte
  c.reader.deadline = monotime () + 80sec
  std.ap.takestatus c.reader c.stream more
}

fn answers = {
  use std.service
  var c = open "fixture.echo/1"
  for i in 0..8 { echo c i (1 + 292 * i) }
  assert std.quic.finish c.stream == std.quic.Ok
  assert ended c == std.quic.Eof
  -- The provider hears the account the relay admitted, never one we name.
  var who = open "fixture.account/1"
  var id = arr 16 byte
  who.reader.deadline = monotime () + 10sec
  assert std.ap.take who.reader who.stream id
  assert std.ap.equal id sys.ap.active.account && ended who == std.quic.Eof
  refused "fixture.unknown/1" service.Unavailable
  refused "fixture.absent/1" service.Unavailable
  refused "fixture.denied/1" service.Denied
  refused "fixture.busy/1" service.Busy
  refused "fixture.lost/1" service.Unavailable
  refused "fixture.invalid/1" service.Unavailable
  print "AP service answers\n"
}

-- Twelve conversations at once beside eleven whose consumer or provider has
-- stalled. An ended one makes room under the same admission, and the others
-- do not notice.
fn together = {
  var stalled = arr 11 Held
  for i in 0..8 { stalled[i].talk = Some (open "fixture.flood/1") }
  for i in 8..11 {
    var c = open "fixture.stalled/1"
    var data = arr 2048 byte
    for _ in 0..16 {
      if std.ap.writestatus c.stream data (monotime () + 50ms) != std.quic.Ok then break
    }
    stalled[i].talk = Some c
  }
  var talks = arr 12 Held
  for i in 0..12 { talks[i].talk = Some (open "fixture.echo/1") }
  let start = monotime ()
  for round in 0..20 {
    for i in 0..12 {
      if let taken = talks[i].talk then {
        var c = taken
        if round % 5 == 4 && i == round / 5 then {
          drop c
          c = open "fixture.echo/1"
        }
        echo c (round * 12 + i) 1000
        talks[i].talk = Some c
      } else assert false
    }
  }
  print "AP service twelve beside eleven stalled, " (int ((monotime () - start) / 1us) / 240) " us an echo\n"
}

-- The provider's own ceiling, met with a retryable answer.
fn full = {
  var talks = arr 32 Held
  var count = 0
  loop {
    let answer, talk = sys.ap.service.open "fixture.echo/1"
    if let c = talk then {
      talks[count].talk = Some c
      count = count + 1
    } else {
      assert answer == std.service.Busy
      break
    }
  }
  for i in 0..count {
    if let taken = talks[i].talk then {
      var c = taken
      echo c i 500
      talks[i].talk = Some c
    }
  }
  talks[0].talk = None
  var again = open "fixture.echo/1"
  echo again 7 500
  print "AP service full at " count " and open again\n"
}

-- A program's end, through the Channel that init would grant for
-- playbit.host/1. The harness's provider echoes after "e" and floods after
-- "f".
type Door = rec requests wchan std.service.Open

fn ask d ref Door, generation u64 -> opt std.service.Conversation = {
  let reply, answers = channel std.service.Conversation 1
  assert send d.requests std.service.Open { generation = generation, reply = reply }
  select {
    recv answers answer => return answer
    until (monotime () + 15sec) => print "AP service Open not answered\n"
  }
  None
}

type Ends = rec tx wchan arr byte, rx rchan arr byte

fn converse d ref Door, mode str -> Ends = {
  let answer = ask d sys.ap.active.generation
  var c = try answer
  assert c.door == std.service.Opened && std.ap.equal c.account sys.ap.active.account
  let out = c.tx
  let inbox = c.rx
  let tx = try out
  let rx = try inbox
  assert send tx (copy mode)
  Ends { tx = tx, rx = rx }
}

fn pour tx wchan arr byte, size int, total int -> int = {
  var sent = 0
  while sent < total {
    var block = arr 3840 byte
    let n = if total - sent < size then total - sent else size
    for i in 0..n { block[i] = byte ((sent + i) % 251) }
    assert send tx (copy block[0..n])
    sent = sent + n
  }
  sent
}

fn collect c ref Ends, total int = {
  var got = 0
  while got < total {
    if let bytes = recv c.rx then {
      for i in 0..bytes.len { assert bytes[i] == byte ((got + i) % 251) }
      got = got + bytes.len
    } else {
      print "AP service lost the reply after " got " of " total " bytes\n"
      assert false
    }
  }
}

-- A request for an earlier account opens nothing. Dropping tx ends the
-- conversation, and the next one follows. A message can take two writes, so
-- a whole reply has to be read beside the request it answers.
fn granted d ref Door = {
  let stale = ask d (sys.ap.active.generation - 1)
  assert (try stale).door == std.service.Changed
  for i in 0..3 {
    let size = if i == 0 then 100 else if i == 1 then 2048 else 3840
    var c = converse d "e"
    let total = size * 800
    let writer = spawn coro pour (clone c.tx) size total
    collect c total
    let _ = await writer
    -- A message interrupts the wait of up to 200 ms for the service.
    let start = monotime ()
    for _ in 0..50 {
      assert send c.tx (copy "\0")
      collect c 1
    }
    assert monotime () - start < 5sec
    drop c
  }
  print "AP service granted\n"
}

fn follow keeper std.vault.Link, commands rchan byte, door wchan std.service.Open -> int = {
  use std.service
  var v = keeper
  var held = Held { }
  var d = Door { requests = door }
  for command in commands {
    if command == 1 then answers ()
    if command == 2 then together ()
    if command == 3 then full ()
    if command == 4 then {
      var c = open "fixture.echo/1"
      echo c 1 100
      held.talk = Some c
      print "AP service held at epoch " sys.ap.epoch "\n"
    }
    if command == 5 then {
      let talk = held.talk
      held.talk = None
      var c = try talk
      let status = ended c
      assert status == std.quic.Lost
      assert !std.ap.writebytes c.stream "late"
      print "AP service held conversation lost\n"
    }
    if command == 6 then {
      assert sys.ap.account.signout v
      refused "fixture.echo/1" service.Offline
      print "AP service signed out\n"
    }
    if command == 7 then {
      refused "fixture.echo/1" service.Unsupported
      print "AP service unsupported\n"
    }
    if command == 9 then granted d
    if command == 10 then {
      -- Let the reply back up behind a program that does not read.
      held.unread = Some (converse d "f")
      std.time.sleep 1sec
      print "AP service reply unread\n"
    }
    if command == 11 then {
      -- The unread conversation is still ours, and has ended all the same.
      let next = converse d "e"
      drop next
      let old = held.unread
      held.unread = None
      var c = try old
      for _ in c.rx { }
      print "AP service unread conversation ended\n"
    }
    if command == 8 then {
      refused "fixture.echo/1" service.Offline
      print "AP service refused\n"
    }
  }
  0
}
