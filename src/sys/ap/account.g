-- Only the Home request loop and a headless enrollment commit a credential.
-- A network worker returns a candidate, and Home confirms it only while the
-- dialog still owns the attempt. The account key and the signing seed stay
-- in the vault: this cell names them and never holds them (docs/vault.md).
type Candidate = rec
  serial u64,
  status byte,
  profile Profile,
  peer arr 16 byte

-- The account ID, display label and email, and the slot of the key pair
-- in use form one sealed identity item.
const IDENTITY str = "identity"

fn identity p ref Profile -> arr byte = {
  var value = buffer 528 byte
  push value 1
  push value p.slot
  for b in p.account { push value b }
  push value (byte p.display.len)
  for b in p.display { push value b }
  push value (byte p.email.len)
  for b in p.email { push value b }
  copy value[0..value.len]
}

fn held value str, p ref Profile -> bool = {
  if value.len < 20 || value[0] != 1 || value[1] != 1 && value[1] != 2 then return false
  let labelsize = int value[18]
  if labelsize > 254 || value.len < 20 + labelsize then return false
  let emailsize = int value[19 + labelsize]
  if emailsize > 254 || value.len != 20 + labelsize + emailsize then return false
  p.slot = value[1]
  for i in 0..16 { p.account[i] = value[2 + i] }
  trim p.display
  trim p.email
  for i in 0..labelsize { push p.display value[19 + i] }
  for i in 0..emailsize { push p.email value[20 + labelsize + i] }
  p.enrolled = true
  true
}

fn forgetunused v ref std.vault.Link, name str -> std.vault.Status = std.vault.outcome v (std.vault.submit v std.vault.ForgetUnused std.vault.Plain name "" "" "")

fn discard v ref std.vault.Link, slot byte = {
  let _ = forgetunused v (std.account.keyname slot)
  let _ = forgetunused v (std.account.signername slot)
}

-- An attempt that ended without a confirmation leaves no key behind. The
-- account key goes first: a late expand then finds nothing to expand.
fn retire v ref std.vault.Link, slot byte = if slot != 0 && slot != active.slot then discard v slot

-- The key slots an attempt holds, the first at 0. The identity names
-- neither pair while a sign-in runs, so reading the vault again would
-- forget them: it leaves a claimed slot's pair alone. A claim starts when
-- this cell hears of the attempt, which is after the key's deposit. A
-- read of the vault between the two still forgets that key. The attempt
-- then finds none and is refused, and the next one works.
global claimed arr std.account.KEYSLOTS bool = arr std.account.KEYSLOTS bool

-- Claims a slot for an attempt. Not one that an attempt holds or the
-- identity names.
fn claim slot byte -> bool = {
  if slot < 1 || int slot > std.account.KEYSLOTS || slot == active.slot || claimed[int slot - 1] then return false
  claimed[int slot - 1] = true
  true
}

-- The end of the attempt that claimed a slot: its pair goes unless the
-- identity names it by now, and the slot is free.
fn release v ref std.vault.Link, slot byte = {
  if slot < 1 || int slot > std.account.KEYSLOTS then return
  retire v slot
  claimed[int slot - 1] = false
}

-- A failed confirmation can leave the earlier credential current after AP
-- fenced its connection. Republish that selection even in the same epoch.
fn selectaccount v ref std.vault.Link = {
  use std.vault
  let generation = active.generation
  let slot = active.slot
  let saved = identity active
  var version = arr 8 byte
  store version 0 generation
  let result = vault.outcome v (vault.submit v vault.SelectAccount vault.Plain (std.account.keyname slot) "" saved version)
  if active.generation != generation then return
  let previous = store.retrygeneration
  store.retrygeneration = if result == vault.Full then generation else 0
  if store.retrygeneration != previous then store.notify store.binding
  if result != vault.Ok && result != vault.Absent && result != vault.Full then print "Garden AP account store unavailable\n"
}

-- What the vault holds is what this cell is. Read after the vault's last
-- put, so a confirmation whose reply was lost is seen, and then forget
-- every pair that neither the identity names nor an attempt holds: a
-- depositor that ended before this cell heard of its key left one, and
-- an identity that does not read names none, though a cell that is signed
-- in keeps the pair it uses. With live, a session or an upload may hold
-- the account, and a change of it advances the epoch before the next
-- channel operation, as confirm and signout do: what holds the earlier
-- account then writes nothing into the new one.
fn reload v ref std.vault.Link, live bool, changed ref bool -> std.vault.Status = {
  if busy then return std.vault.Full
  busy = true
  let status = loadidentity v live changed
  busy = false
  status
}

global busy bool
global uncertain bool

fn loadidentity v ref std.vault.Link, live bool, changed ref bool -> std.vault.Status = {
  use std.vault
  let status, kept = vault.get v IDENTITY
  if status != vault.Ok && status != vault.Absent && status != vault.Damaged then return status
  var result = status
  if status == vault.Ok then {
    let same = kept.len >= 20 && active.enrolled && active.slot == kept[1] && std.ap.equal active.account kept[2..18]
    if !held kept active then result = vault.Damaged else if !same then {
      active.token = arr 32 byte
      active.scope = arr 32 byte
      changed = true
      accountchanged live
    }
    if result == vault.Ok then { selectaccount v }
  } else if status == vault.Absent && active.enrolled then {
    forgotten ()
    changed = true
    accountchanged live
  }
  if result == vault.Ok || result == vault.Absent then {
    if uncertain then changed = true
    uncertain = false
  }
  for slot in 1..std.account.KEYSLOTS + 1 { if !claimed[slot - 1] then retire v (byte slot) }
  result
}

fn forgotten = {
  active.account = arr 16 byte
  active.slot = 0
  trim active.display
  trim active.email
  active.token = arr 32 byte
  active.scope = arr 32 byte
  active.enrolled = false
}

-- The vault's signature over a login transcript, by the slot's signing
-- key. The transcript's bytes stay in here, off the caller's data stacks.
fn proof v ref std.vault.Link, slot byte, name str, identity str, login std.ap.Login, nonce str -> bool, arr 64 byte = std.vault.sign v (std.account.signername slot) (std.ap.transcript name identity login nonce)

-- One sign-in with the key deposited under the attempt's slot. The vault
-- expands that key into the signing seed and signs the challenge.
fn attempt q ref std.quic.Service, v ref std.vault.Link, p Profile, slot byte, email str, serial u64 -> Candidate = {
  use std.ap std.account std.vault
  var answer = Candidate { serial = serial, status = account.OFFLINE }
  let signer = account.signername slot
  let cleaned = forgetunused v signer
  if cleaned != vault.Ok && cleaned != vault.Absent then return answer
  let expanded = vault.expand v (account.keyname slot) "app.playbit.account-key.v1" "app.playbit.account.signing.v1" signer vault.Signs
  if expanded == vault.Absent then answer.status = account.REFUSED
  if expanded != vault.Ok then return answer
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
          let signed, signature = proof v slot p.name[0..p.namesize] email ap.EmailLogin nonce
          if signed && ap.writebytes s (ap.proofframe signature) then {
            let admission = ap.signedin reader s session
            if admission == ap.Refused then answer.status = account.REFUSED
            if admission == ap.Admitted then {
              let scoped, scope = vault.derive v (account.keyname slot) session.token
              if scoped then {
                answer.profile = p
                answer.profile.slot = slot
                answer.profile.enrolled = true
                answer.profile.account = session.account
                answer.profile.display = session.display
                answer.profile.token = session.token
                answer.profile.scope = scope
                trim answer.profile.email
                for b in email { push answer.profile.email b }
                answer.peer = session.id
                answer.status = account.OFFER
              }
            }
          }
        }
        if reader.malformed then std.quic.closewitherror connection 1
      }
    }
  }
  answer
}

fn prove service std.quic.Service, keeper std.vault.Link, p Profile, slot byte, email arr byte, serial u64, out wchan Candidate -> int = {
  var q = service
  var v = keeper
  let _ = send out (attempt q v p slot email serial)
  0
}

-- A lost reply can follow a durable commit. Read the identity under the
-- fence before letting the owner reconnect to either replica.
fn readback v ref std.vault.Link, live bool -> std.vault.Status = {
  var changed = false
  let status = loadidentity v live changed
  if status != std.vault.Ok && status != std.vault.Absent then {
    uncertain = true
    forgotten ()
    accountchanged live
    store.withdraw ()
  }
  status
}

fn confirm v ref std.vault.Link, c ref Candidate, live bool -> bool = {
  use std.vault
  if busy then return false
  busy = true
  let replaced = active.slot
  if live then fence ()
  let stored = vault.outcome v (vault.submit v vault.Confirm vault.Plain (std.account.keyname c.profile.slot) "" (identity c.profile) "")
  if stored != vault.Ok then {
    store.upcoming = std.account.Selection { }
    let committed = (stored == vault.Closed || stored == vault.Full || stored == vault.Damaged) && readback v live == vault.Ok && active.slot == c.profile.slot && std.ap.equal active.account c.profile.account
    if live then store.settled ()
    busy = false
    return committed
  }
  uncertain = false
  active.account = c.profile.account
  active.slot = c.profile.slot
  active.display = c.profile.display
  active.email = c.profile.email
  active.token = c.profile.token
  active.scope = c.profile.scope
  active.enrolled = true
  accountchanged live
  if live then store.settled ()
  selectaccount v
  if replaced != 0 && replaced != active.slot then discard v replaced
  busy = false
  true
}

-- Fence every authenticated transport before submitting the durable intent.
fn fence = {
  store.fence ()
  epoch = epoch + 1
  uploadconnection = None
  active.token = arr 32 byte
  active.scope = arr 32 byte
}

fn signout v ref std.vault.Link -> bool = {
  use std.vault
  if busy then return false
  busy = true
  fence ()
  var status = vault.Full
  let deadline = monotime () + 3sec
  while status == vault.Full && monotime () < deadline {
    status = vault.outcome v (vault.submit v vault.SignOut vault.Plain "" "" "" "")
  }
  if status != vault.Ok && status != vault.Absent then {
    let committed = (status == vault.Closed || status == vault.Full) && readback v true == vault.Absent
    store.settled ()
    busy = false
    return committed
  }
  uncertain = false
  forgotten ()
  accountchanged true
  store.settled ()
  busy = false
  true
}

-- Acknowledge durable changes to Home before waiting for a sharing session
-- to wake. A word on stop ends this loop: a select never hears that it was
-- canceled, and would hold its data stacks for good. An attempt its Home
-- left unconfirmed goes with it.
fn serve q std.quic.Service, keeper std.vault.Link, rx rchan arr byte, tx wchan arr byte, wake wchan arr byte, stop rchan bool = {
  var v = keeper
  let out, results = channel Candidate 1
  var job = HomeWork { }
  var serial = u64 0
  var pending = false
  var slot = byte 0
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
            release v slot
            slot = 0
            candidate = Candidate { }
            let named = if command.len > 10 then command[9] else byte 0
            if command.len <= 264 && claim named then {
              slot = named
              job.worker = Some (go prove std.quic.Service { clone q.out } (std.vault.share v) active slot (copy command[10..command.len]) serial (clone out))
            } else {
              let _ = send tx (account.packet account.REFUSED serial "")
            }
          } else if op == account.CONFIRM && generation == serial && pending && candidate.status == account.OFFER then {
            pending = false
            let before = epoch
            let confirmed = confirm v candidate true
            release v slot
            slot = 0
            if confirmed then {
              let _ = send tx (account.packet account.STATUS serial active.display)
            } else {
              let _ = send tx (account.packet (if uncertain then account.UNCONFIRMED else account.OFFLINE) serial "")
            }
            if epoch != before then { let _ = send wake (copy "\0") }
            candidate = Candidate { }
          } else if op == account.CANCEL && generation == serial || op == account.SIGNOUT && generation > serial then {
            job.worker = None
            release v slot
            slot = 0
            candidate = Candidate { }
            serial = generation
            pending = false
            if op == account.SIGNOUT then {
              let before = epoch
              if signout v then {
                let _ = send tx (account.packet account.STATUS generation "")
              } else {
                let _ = send tx (account.packet (if uncertain then account.UNCONFIRMED else account.OFFLINE) generation "")
              }
              if epoch != before then { let _ = send wake (copy "\0") }
            }
          }
        }
      }
      recv stop _ => {
        job.worker = None
        release v slot
        return
      }
      recv results value => {
        if value.serial == serial && pending then {
          job.worker = None
          candidate = value
          if value.status != account.OFFER then {
            release v slot
            slot = 0
          }
          let _ = send tx (account.packet value.status serial "")
        }
      }
    }
  }
}
