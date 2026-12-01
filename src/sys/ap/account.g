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
    let _, conn = std.quic.connect q p.ip p.port p.name[0..p.namesize] ap.ALPN p.ca[0..p.casize]
    if let accepted = conn then {
      var connection = accepted
      let _, stream = std.quic.firststream connection
      if let ready = stream then {
        var s = ready
        var reader = ap.Reader { deadline = monotime () + 10sec }
        var session = ap.Session { }
        let nonce = ap.emailchallenge reader s email
        if nonce.len == 32 then {
          let proof = ap.proof p.name[0..p.namesize] email key ap.EmailLogin nonce
          if ap.writebytes s proof then {
            let admission = ap.signedin reader s session
            if admission == ap.Refused then answer.status = std.account.REFUSED
            if admission == ap.Admitted then {
              answer.profile = p
              answer.profile.seed = key
              answer.profile.enrolled = true
              answer.profile.account = session.account
              answer.profile.display = session.display
              answer.profile.token = session.token
              answer.profile.scope = std.quic.crypto.hmac key session.token
              trim answer.profile.email
              for b in email { push answer.profile.email b }
              answer.peer = session.id
              answer.status = std.account.OFFER
            }
          }
        }
        if reader.malformed then std.quic.closewitherror connection 1
      }
    }
  }
  let _ = send out answer
  0
}

-- Use the SignedIn peer ID or 16 bytes of the CLI enrollment salt.
-- Including the plaintext keeps distinct records under distinct keys.
fn save p ref Profile, nonce str = {
  use std.ap.crypto
  assert nonce.len == 16
  var body = buffer 557 byte
  for b in p.account { push body b }
  for b in p.seed { push body b }
  for b in p.display { push body b }
  push body 0
  for b in p.email { push body b }
  var material = buffer 610 byte
  for b in "garden.ap.profile.salt.v1" { push material b }
  for b in nonce { push material b }
  for b in body { push material b }
  let salt = std.quic.crypto.hmac p.unlock material
  let secret = std.quic.crypto.hmac p.unlock salt
  var keys = crypto.Keys { crypto.schedule secret }
  for _ in 0..16 { push body 0 }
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
                let _ = send tx (account.packet account.REFUSED serial "")
              }
            } else {
              let _ = send tx (account.packet account.REFUSED serial "")
            }
          } else if op == account.CONFIRM && generation == serial && pending && candidate.status == account.OFFER then {
            pending = false
            save candidate.profile candidate.peer
            active.account = candidate.profile.account
            active.seed = candidate.profile.seed
            active.display = candidate.profile.display
            active.email = candidate.profile.email
            active.token = candidate.profile.token
            active.scope = candidate.profile.scope
            active.enrolled = true
            candidate = Candidate { }
            accountchanged ()
            let _ = send tx (account.packet account.STATUS serial active.display)
            let _ = send wake (copy "\0")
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
              trim active.email
              active.token = arr 32 byte
              active.scope = arr 32 byte
              active.enrolled = false
              accountchanged ()
              let _ = send tx (account.packet account.STATUS generation "")
              let _ = send wake (copy "\0")
            }
          }
        }
      }
      recv results value => {
        if value.serial == serial && pending then {
          job.worker = None
          candidate = value
          let _ = send tx (account.packet value.status serial "")
        }
      }
    }
  }
}
