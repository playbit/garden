-- Only the Home request loop commits a credential. A network worker returns
-- a candidate, and Home confirms it only while the dialog still owns the attempt.
type Candidate = rec
  serial u64,
  status byte,
  profile Profile,
  peer arr 16 byte

fn prove service std.quic.Service, p Profile, key arr 16 byte, email arr byte, serial u64, out wchan Candidate -> int = {
  var q = service
  var answer = Candidate { serial = serial, status = std.account.OFFLINE }
  if p.casize != 0 && !std.ap.equal p.ip (arr 4 byte) then {
    let status, conn = std.quic.connect q p.ip p.port p.name[0..p.namesize] "garden-ap/1" p.ca[0..p.casize]
    if let accepted = conn then {
      var connection = accepted
      let opened, stream = std.quic.open connection
      if let ready = stream then {
        var s = ready
        var reader = std.ap.Reader { }
        var session = std.ap.Session { }
        let admission = std.ap.loginemail reader s p.name[0..p.namesize] email key session
        if admission == std.ap.Refused then answer.status = std.account.REFUSED
        if admission == std.ap.Admitted then {
          let identity = std.ap.readframe reader s
          if identity.len >= 18 && identity.len <= 271 && identity[0] == std.ap.IDENTITY then {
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
  var keys = std.ap.crypto.Keys { std.ap.crypto.schedule secret }
  for i in 0..16 { push body 0 }
  assert std.ap.crypto.seal keys 1 "garden.ap.profile.v1" body
  trim credential
  for b in salt { push credential b }
  for b in body { push credential b }
  commit credential
}

-- Acknowledge durable changes to Home before waiting for a sharing session to wake.
fn serve q std.quic.Service, rx rchan arr byte, tx wchan arr byte, wake wchan arr byte, paste wchan arr byte = {
  let out, results = channel Candidate 1
  var job = HomeWork { }
  var serial = u64 0
  var pending = false
  var candidate = Candidate { }
  loop {
    select {
      recv rx command => {
        if command.len >= 9 then {
          let generation = std.account.serial command
          let op = command[0]
          if op == std.account.PASTE && command.len == 9 then {
            let sent = send paste (copy command[1..9])
          } else if op == std.account.BEGIN && generation > serial then {
            serial = generation
            pending = true
            job.worker = None
            candidate = Candidate { }
            if command.len > 32 && command.len <= 286 then {
              if let key = std.account.seed command[9..32] then {
                job.worker = Some (go prove std.quic.Service { clone q.out } active key (copy command[32..command.len]) serial (clone out))
              } else {
                let sent = send tx (std.account.packet std.account.REFUSED serial "")
              }
            } else {
              let sent = send tx (std.account.packet std.account.REFUSED serial "")
            }
          } else if op == std.account.CONFIRM && generation == serial && pending && candidate.status == std.account.OFFER then {
            pending = false
            save candidate
            active.account = candidate.profile.account
            active.seed = candidate.profile.seed
            active.display = candidate.profile.display
            active.enrolled = true
            candidate = Candidate { }
            epoch = epoch + 1
            let sent = send tx (std.account.packet std.account.STATUS serial active.display)
            let refreshed = send wake (copy "\0")
          } else if op == std.account.CANCEL && generation == serial || op == std.account.SIGNOUT && generation > serial then {
            job.worker = None
            candidate = Candidate { }
            serial = generation
            pending = false
            if op == std.account.SIGNOUT && active.enrolled then {
              trim credential
              commit credential
              active.seed = arr 16 byte
              active.account = arr 16 byte
              trim active.display
              active.enrolled = false
              epoch = epoch + 1
              let sent = send tx (std.account.packet std.account.STATUS generation "")
              let refreshed = send wake (copy "\0")
            }
          }
        }
      }
      recv results value => {
        if value.serial == serial && pending then {
          job.worker = None
          candidate = value
          let sent = send tx (std.account.packet value.status serial "")
        }
      }
    }
  }
}
