-- Conversations with the services that the AP is configured to reach, such
-- as playbit.host/1 (ap/protocol.md, "Service streams"). Each is a stream of
-- the signed-in account's connection and ends with it: on sign-out, account
-- change, revocation or loss.

-- The first bytes from the service can arrive with the answer, so read
-- through reader. To the hosting service the end of the request means that
-- its client is gone. Keep the sending side open until the reply is complete.
type Talk = rec stream std.quic.Stream, reader std.ap.Reader

-- Offline says nothing about what the service heard. Never repeat what
-- starts something on another conversation. Ask what became of it.
fn open name str -> std.service.Door, opt Talk = {
  use std.service
  assert name.len > 0 && name.len <= 64
  let version = epoch
  let opened, serial = link.take link.OpenService
  if let ready = opened then {
    use std.ap
    var stream = ready
    var r = ap.Reader { deadline = monotime () + 10sec }
    var request = buffer 69 byte
    for b in ap.header ap.OPEN_SERVICE name.len { push request b }
    for b in name { push request b }
    if !writecurrent stream request version r.deadline then return service.Offline, None
    let n, op = ap.prefix r stream
    if n != 1 || epoch != version then return service.Offline, None
    if op == ap.SERVICE_OPENED then {
      r.deadline = 0
      return service.Opened, Some Talk { stream = stream, reader = r }
    }
    if op == ap.SERVICE_UNAVAILABLE then return service.Unavailable, None
    if op == ap.SERVICE_DENIED then return service.Denied, None
    if op == ap.SERVICE_BUSY then return service.Busy, None
    return service.Offline, None
  }
  if serial == link.BASELINE then return service.Unsupported, None
  if serial >= 0 then service.Busy, None else service.Offline, None
}

-- One program's requests for one service, one conversation at a time.
fn serve name str, requests rchan std.service.Open -> int = {
  for request in requests {
    let version = epoch
    let door, talk = if request.generation == active.generation then open name else std.service.Changed, None
    var answer = std.service.Conversation { door = door }
    if let opened = talk then {
      let tx, input = channel arr byte 1
      let output, rx = channel arr byte 1
      answer.account = active.account
      answer.tx = Some tx
      answer.rx = Some rx
      if epoch == version && send request.reply answer then carry opened input output version
    } else {
      let _ = send request.reply answer
    }
  }
  0
}

-- The stream has one caller. A message from the program interrupts the
-- wait for the service. A program that does not read holds back only this
-- conversation's reply, and can still give it up.
fn carry talk Talk, input rchan arr byte, output wchan arr byte, version int = {
  var t = talk
  let s = ref t.stream
  let r = ref t.reader
  while epoch == version {
    var payload = copy ""
    if r.begin != r.end then {
      select {
        send output (copy r.pending[r.begin..r.end]) sent => {
          if !sent then return
          r.begin = r.end
        }
        recv input message => if let bytes = message then payload = bytes else return
      }
    } else {
      use std.quic
      if !send s.out (encode quic.Header { op = quic.WaitRead }) then return
      var reply = copy ""
      select {
        recv s.inbox data => if let bytes = data then reply = bytes else return
        recv input message => {
          if let bytes = message then payload = bytes else return
          if !send s.out (encode quic.Header { op = quic.Interrupt }) then return
          if let data = recv s.inbox then reply = data else return
        }
      }
      let status, count = quic.readreply quic.WaitRead reply r.pending
      if status != quic.Ok && status != quic.Again then return
      r.begin = 0
      r.end = count
    }
    if payload.len > 0 && !writecurrent s payload version (monotime () + 10sec) then return
  }
}
