-- Bring a message to every receiver of the filesystem service at once: every
-- session waits for the transfer worker, whose transfer is held with all its
-- waiters, and then a fault for each installed inbox and an attachment on
-- both roots arrive. The service must refuse the attachments and live.
-- Running out of data stacks would end it (sys.fs.SESSIONS).
const SESSIONS int = sys.fs.SESSIONS

const INBOXES int = 8

fn frame tag str, body str -> arr byte = {
  var bytes = buffer 2048 byte
  for b in tag { push bytes b }
  push bytes (byte (body.len / 256))
  push bytes (byte (body.len % 256))
  for b in body { push bytes b }
  copy bytes[0..bytes.len]
}

-- The browser's side: serve the descriptor and hold any other body.
fn origin requests rchan arr byte, replies wchan arr byte, id std.fs.Digest, descriptor std.fs.BlobInfo, holding wchan bool = {
  let key = std.base58.encode id
  var sent = false
  for packet in requests {
    let op = packet[16]
    let known = std.ap.equal packet[18..18 + int packet[17]] key
    if op == 0 then {
      let _ = send replies (frame packet[0..16] "https://a.example/")
    } else if op == 1 then {
      sent = false
      let _ = send replies (frame packet[0..16] "")
    } else if known then {
      let _ = send replies (frame packet[0..16] (if sent then "" else descriptor[0..64]))
      sent = true
    } else {
      let _ = send holding true
    }
  }
}

fn session root ref std.fs.Root, scope int -> std.fs.Session = {
  let status, opened = std.fs.connect root std.fs.Ordinary (arr 32 byte) scope
  assert status == std.fs.Ok
  try opened
}

fn attach root ref std.fs.Root, access std.fs.Access, blob std.fs.Digest, acknowledge bool, scope int, pages opt rchan std.fs.Page -> std.fs.Session = {
  use std.fs
  let q, requests = channel fs.Request 1
  let answer, replies = channel fs.Reply 1
  assert send root.tx fs.Attach { requests, answer, access, blob, acknowledge, scope, pages }
  fs.Session { tx = Some q, rx = Some replies }
}

fn fault inboxes ref arr 8 opt wchan std.fs.Page, i int, answer wchan std.fs.PageReply = {
  if let port = inboxes[i] then {
    assert send port std.fs.Page { 0, answer }
    inboxes[i] = Some port
  }
}

fn refused s ref std.fs.Session = {
  if let port = s.rx then {
    s.rx = None
    let reply = recv port
    if let r = reply then assert r.status == std.fs.Full else panic "the filesystem service ended"
  }
}

-- The service must know the descriptor before a fault can fetch.
-- The Channel a wait slept on stays until the next change.
fn main = {
  use std.fs
  var descriptor = arr 64 byte
  store descriptor 0 (load u64 "GRDNBLB2" 0)
  store descriptor 8 100
  store descriptor 32 (sha256 "a manifest")
  let id = sha256 descriptor
  let roottx, rootrx = channel fs.Attach 8
  let sourcetx, sourcerx = channel fs.Attach 8
  let toweb, requests = channel arr byte 1
  let replies, fromweb = channel arr byte 1
  let tovault, asked = channel arr byte 1
  let answered, fromvault = channel arr byte 1
  let notice, notices = channel std.vault.FsNotice 1
  assert send notice std.vault.FsNotice { Some tovault, Some fromvault }
  var mount = sys.fs.Mount { root = rootrx, source = Some sourcerx, websend = Some toweb, webrecv = Some fromweb, notices = Some notices, first = 2, last = 100 }
  mount.filesystem[0] = 1
  mount.epoch[0] = 1
  let boot, inbox = channel sys.fs.Mount 1
  assert send boot mount
  let service = try spawn prog service.main "archive" inbox
  let holding, held = channel bool 1
  let web = spawn coro origin requests replies id descriptor holding
  var root = fs.Root { roottx }
  var source = fs.Root { sourcetx }
  {
    var s = session (ref source) 0
    var q = fs.Request { op = fs.SHARE_RANGE }
    store q.data 0 id
    let r = fs.call s q
    assert r.status == fs.Ok
  }
  {
    var s = session (ref root) 1
    let made = fs.openat s (fs.any ()) "note" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    assert made.status == fs.Ok
    let closed = fs.close s made.file 0 fs.RequestId { 1, 1 }
    assert closed.status == fs.Ok
    let q = fs.Request { op = fs.WAIT, filesystem = closed.info.filesystem, offset = closed.info.file, expected = closed.info.revision }
    if let port = s.tx then {
      assert send port q
      s.tx = Some port
    }
    select { until (monotime () + 100ms) => { } }
  }
  var inboxes = arr INBOXES opt wchan fs.Page
  for i in 0..INBOXES {
    let faults, pages = channel fs.Page 4
    inboxes[i] = Some faults
    let _ = attach (ref source) fs.Payload id false (-100) (Some pages)
  }
  let answer, answers = channel fs.PageReply 16
  for i in 0..4 {
    fault inboxes i (clone answer)
    if i == 0 then { let _ = recv held }
  }
  var asking = arr SESSIONS opt fs.Session
  for i in 0..SESSIONS {
    var s = session (ref source) 0
    var q = fs.Request { op = fs.SHARE_RANGE }
    store q.data 0 (sha256 "another")
    if let port = s.tx then {
      assert send port q
      s.tx = Some port
    }
    asking[i] = Some s
  }
  select { until (monotime () + 200ms) => { } }
  let _, pages = channel fs.Page 1
  let _, more = channel fs.Page 1
  var pager = attach (ref source) fs.Payload id true 0 (Some pages)
  var extra = attach (ref root) fs.Ordinary (arr 32 byte) true 1 (Some more)
  for i in 0..INBOXES { fault inboxes i (clone answer) }
  refused pager
  refused extra
  print "fs_records: " SESSIONS " sessions waiting, " INBOXES " faults at once and two attachments refused\n"
  drop answers
  drop asked
  drop answered
  drop notice
  drop web
  drop service
}
