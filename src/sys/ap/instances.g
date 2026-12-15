-- One ordinary topic, independent of the selected store and of Home.
-- The AP cell lives with this root. Scope its random name to the account
-- so the same boot does not advertise the same ID to two accounts.
global nonce arr 32 byte

global latest std.instances.View

type Signal = rec out opt wchan bool

global changed Signal
global reader Signal

fn wake target ref Signal = {
  if let tx = target.out then {
    select {
      send tx true _ => { }
      default => { }
    }
    target.out = Some tx
  }
}

fn publish rows std.instances.View = {
  latest = rows
  if rows.generation != 0 then wake reader
  print "Garden instances online=" rows.online " count=" rows.count "\n"
}

fn reset = {
  var rows = std.instances.View { generation = active.generation }
  if active.enrolled then {
    let id = std.quic.crypto.hmac nonce active.account
    std.blit rows.ids[0] id[0..16]
    rows.count = 1
  }
  publish rows
  wake changed
}

-- Retain the binding per membership, including two routes to one boot
-- during reconnect. Removing either route leaves the other intact.
type Names = rec ids arr 31 arr 16 byte

fn project names ref Names, local arr 16 byte, generation u64 -> std.instances.View = {
  var rows = std.instances.View { generation = generation, online = 1, count = 1 }
  rows.ids[0] = local
  for id in names.ids {
    if !std.ap.equal id (arr 16 byte) && std.instances.find rows id < 0 then {
      rows.ids[int rows.count] = id
      rows.count = rows.count + 1
    }
  }
  rows
}

fn current version int, serial int -> bool = version == epoch && serial == link.generation && active.enrolled

-- One broadcast reaches the snapshot. Existing members reply to the
-- new peer on Presence. No polling and no pair election.
-- A joiner may have left or filled its queue before our reply.
-- Refresh the survivors without losing this membership.
fn membership stream std.quic.Stream, secret arr 32 byte, version int, serial int = {
  use std.ap
  var s = stream
  var r = ap.Reader { }
  var state = ap.Session { account = active.account, root = secret, room = channel.topic secret, envelope = ap.LinkEnvelope }
  if !ap.writeframe s ap.JOIN state.room || !ap.snapshot r s state || !current version serial then return
  var names = Names { }
  let local = latest.ids[0]
  let generation = active.generation
  publish (project names local generation)
  let zero = arr 16 byte
  if !ap.equal state.peers[0].peer zero && !transmit state s version zero local then return
  while current version serial {
    if r.begin == r.end then {
      let status, size = std.quic.readinto s true r.pending
      if status == std.quic.Again then continue
      if status != std.quic.Ok then return
      r.begin = 0
      r.end = size
    }
    r.deadline = monotime () + 10sec
    let n, op = ap.prefix r s
    if n == 0 || !current version serial then return
    if op == ap.MESSAGE then {
      if n != 89 + local.len then return
      var id = arr 16 byte
      let message = ap.readmessage state r s n "" { pos bytes =>
        std.blit id[pos..pos + bytes.len] bytes
        true
      }
      if let hello = message then {
        let slot = ap.locate state hello.sender
        if !current version serial || slot < 0 then return
        if !ap.equal state.peers[slot].account state.account || ap.equal id zero then continue
        if !ap.equal names.ids[slot] zero then continue
        names.ids[slot] = id
      } else return
    } else {
      let frame = ap.control r s n op
      if frame.len == 0 || !current version serial then return
      if op == ap.ACCEPTED || op == ap.UNAVAILABLE then {
        let seq = std.quic.crypto.paddedword frame 1
        if seq > state.seq || seq != state.ack + 1 then return
        state.ack = seq
        if op == ap.UNAVAILABLE && !transmit state s version zero local then return
        continue
      }
      if op != ap.PRESENCE then return
      let peer = frame[33..49]
      let old = ap.locate state peer
      if !ap.presence state frame then return
      if frame[65] == 1 then {
        if ap.equal frame[49..65] state.account && !transmit state s version peer local then return
        continue
      }
      names.ids[old] = zero
    }
    publish (project names local generation)
  }
}

-- One attempt per backoff, even if the peer has no stream credit.
fn serve keeper std.vault.Link -> int = {
  var v = keeper
  let signal, changes = channel bool 1
  reset ()
  changed.out = Some signal
  var delay = 250ms
  loop {
    select {
      recv changes _ => delay = 250ms
      default => { }
    }
    if !active.enrolled || link.incompatible || link.refused == epoch then {
      let _ = recv changes
      continue
    }
    let version = epoch
    var context = buffer 64 byte
    for b in "garden.instances.v1\0" { push context b }
    for b in active.account { push context b }
    let ok, secret = std.vault.derive v (std.account.keyname active.slot) context
    if ok && epoch == version then {
      if account.settled account.attempts && epoch == version && link.refused != version then {
        var result = link.request link.Open active.slot ""
        if let tx = result.tx then if let rx = result.rx then {
          if current version result.serial then membership std.quic.Stream { tx, rx } secret version result.serial
        }
      }
    }
    if latest.online != 0 then {
      var offline = std.instances.View { generation = latest.generation, count = 1 }
      offline.ids[0] = latest.ids[0]
      publish offline
      delay = 1sec
    }
    select {
      recv changes _ => delay = 250ms
      until (monotime () + delay) => if delay < 4sec then delay = delay + delay
    }
  }
}
