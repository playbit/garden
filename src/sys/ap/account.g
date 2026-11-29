-- Only the Home request loop commits a credential. A network worker returns
-- a candidate, and Home confirms it only while the dialog still owns the attempt.
type Candidate = rec
  serial u64,
  status byte,
  profile Profile,
  peer arr 16 byte

fn prove service std.quic.Service, p Profile, key arr 16 byte, email arr byte, serial u64, out wchan Candidate -> int = {
  use std.ap
  var q = service
  var answer = Candidate { serial = serial, status = std.account.OFFLINE }
  if p.casize != 0 && !ap.equal p.ip (arr 4 byte) then {
    let status, conn = std.quic.connect q p.ip p.port p.name[0..p.namesize] "garden-ap/1" p.ca[0..p.casize]
    if let accepted = conn then {
      var connection = accepted
      let opened, stream = std.quic.open connection
      if let ready = stream then {
        var s = ready
        var reader = ap.Reader { }
        var session = ap.Session { }
        let admission = ap.loginemail reader s p.name[0..p.namesize] email key session
        if admission == ap.Refused then answer.status = std.account.REFUSED
        if admission == ap.Admitted then {
          let identity = ap.readframe reader s
          if identity.len >= 18 && identity.len <= 271 && identity[0] == ap.IDENTITY then {
            answer.profile = p
            answer.profile.seed = key
            answer.profile.enrolled = true
            trim answer.profile.display
            for i in 0..16 { answer.profile.account[i] = identity[i + 1] }
            for b in identity[17..identity.len] { push answer.profile.display b }
            answer.peer = session.id
            answer.status = std.account.OFFER
          }
        }
      }
    }
  }
  let sent = send out answer
  0
}

-- Bind the salt to the fresh WELCOME and plaintext. Distinct plaintexts
-- get distinct keys even if a relay repeats a peer ID.
fn save candidate ref Candidate = {
  use std.ap.crypto
  let p = candidate.profile
  var body = buffer 302 byte
  for b in p.account { push body b }
  for b in p.seed { push body b }
  for b in p.display { push body b }
  var material = buffer 352 byte
  for b in "garden.ap.profile.salt.v1" { push material b }
  for b in candidate.peer { push material b }
  for b in body { push material b }
  let salt = std.quic.crypto.hmac p.unlock material
  let secret = std.quic.crypto.hmac p.unlock salt
  var keys = crypto.Keys { crypto.schedule secret }
  for i in 0..16 { push body 0 }
  assert crypto.seal keys 1 "garden.ap.profile.v1" body
  trim credential
  for b in salt { push credential b }
  for b in body { push credential b }
  commit credential
}

-- Acknowledge durable changes to Home before waiting for a sharing session to wake.
fn serve q std.quic.Service, rx rchan arr byte, tx wchan arr byte, wake wchan arr byte = {
  let out, results = channel Candidate 1
  var job = HomeWork { }
  var serial = u64 0
  var pending = false
  var candidate = Candidate { }
  loop {
    use std.account
    select {
      recv rx command => {
        if command.len >= 9 then {
          let generation = account.serial command
          let op = command[0]
          if op == account.BEGIN && generation > serial then {
            serial = generation
            pending = true
            job.worker = None
            candidate = Candidate { }
            if command.len > 32 && command.len <= 286 then {
              if let key = account.seed command[9..32] then {
                job.worker = Some (go prove std.quic.Service { clone q.out } active key (copy command[32..command.len]) serial (clone out))
              } else {
                let sent = send tx (account.packet account.REFUSED serial "")
              }
            } else {
              let sent = send tx (account.packet account.REFUSED serial "")
            }
          } else if op == account.CONFIRM && generation == serial && pending && candidate.status == account.OFFER then {
            pending = false
            save candidate
            active.account = candidate.profile.account
            active.seed = candidate.profile.seed
            active.display = candidate.profile.display
            active.enrolled = true
            candidate = Candidate { }
            epoch = epoch + 1
            let sent = send tx (account.packet account.STATUS serial active.display)
            let refreshed = send wake (copy "\0")
          } else if op == account.CANCEL && generation == serial || op == account.SIGNOUT && generation > serial then {
            job.worker = None
            candidate = Candidate { }
            serial = generation
            pending = false
            if op == account.SIGNOUT && active.enrolled then {
              trim credential
              commit credential
              active.seed = arr 16 byte
              active.account = arr 16 byte
              trim active.display
              active.enrolled = false
              epoch = epoch + 1
              let sent = send tx (account.packet account.STATUS generation "")
              let refreshed = send wake (copy "\0")
            }
          }
        }
      }
      recv results value => {
        if value.serial == serial && pending then {
          job.worker = None
          candidate = value
          let sent = send tx (account.packet value.status serial "")
        }
      }
    }
  }
}
