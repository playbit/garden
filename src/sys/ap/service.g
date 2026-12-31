-- Conversations with the services that the AP is configured to reach, such
-- as playbit.host/1 (ap/protocol.md, "Service streams"). Each is a stream of
-- the signed-in account's connection and ends with it: on sign-out, account
-- change, revocation or loss.

-- The first bytes from the service can arrive with the answer, so read
-- through reader. To the hosting service the end of the request means that
-- its client is gone. Keep the sending side open until the reply is complete.
-- serial is the connection's, link.generation while it lasts.
type Talk = rec stream std.quic.Stream, reader std.ap.Reader, serial int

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
      return service.Opened, Some Talk { stream = stream, reader = r, serial = serial }
    }
    if op == ap.SERVICE_UNAVAILABLE then return service.Unavailable, None
    if op == ap.SERVICE_DENIED then return service.Denied, None
    if op == ap.SERVICE_BUSY then return service.Busy, None
    return service.Offline, None
  }
  if serial == link.BASELINE then return service.Unsupported, None
  if serial >= 0 then service.Busy, None else service.Offline, None
}

-- One program's requests for one service, one conversation at a time. The
-- account can change while an open waits for its answer.
fn serve name str, requests rchan std.service.Open -> int = {
  for request in requests {
    use std.service
    let version = epoch
    let door, talk = if request.generation == active.generation then open name else service.Changed, None
    if epoch == version && door == service.Opened then {
      let tx, input = channel arr byte 1
      let output, rx = channel arr byte 1
      let answer = service.Conversation { door = door, account = active.account, tx = Some tx, rx = Some rx }
      if send request.reply answer then carry (try talk) input output version
    } else {
      var refusal = door
      if request.generation != active.generation then refusal = service.Changed else if door == service.Opened then refusal = service.Offline
      let _ = send request.reply service.Conversation { door = refusal }
    }
  }
  0
}

-- The stream has one caller. A message from the program interrupts the
-- wait for the service. Reading goes on while a message waits for credit,
-- since the service may take no more until its reply is read. A program that
-- does not read holds back only this conversation, and only while the
-- connection lasts.
fn carry talk Talk, input rchan arr byte, output wchan arr byte, version int = {
  var t = talk
  let s = ref t.stream
  let r = ref t.reader
  var payload = copy ""
  var written = 0
  var deadline = monotime ()
  while epoch == version {
    use std.quic
    var full = false
    if written < payload.len then {
      let end = if payload.len < written + 2048 then payload.len else written + 2048
      let status = quic.write s payload[written..end]
      full = status == quic.Again
      if status == quic.Ok then {
        written = end
        deadline = monotime () + 10sec
      } else if !full || monotime () >= deadline then return
    }
    let more = written < payload.len
    if r.begin != r.end then {
      if more then select {
        send output (copy r.pending[r.begin..r.end]) sent => {
          if !sent then return
          r.begin = r.end
        }
        until (monotime () + 1ms) => { }
      } else select {
        send output (copy r.pending[r.begin..r.end]) sent => {
          if !sent then return
          r.begin = r.end
        }
        recv input message => {
          if let bytes = message then payload = bytes else return
          written = 0
          deadline = monotime () + 10sec
        }
        until (monotime () + 200ms) => { }
      }
      if r.begin != r.end && t.serial != link.generation then return
    } else {
      var status = quic.Again
      var count = 0
      if more then {
        let now, size = quic.readinto s false r.pending
        status = now
        count = size
        if full && status == quic.Again then std.time.sleep 1ms
      } else {
        if !send s.out (encode quic.Header { op = quic.WaitRead }) then return
        var reply = copy ""
        select {
          recv s.inbox data => if let bytes = data then reply = bytes else return
          recv input message => {
            if let bytes = message then payload = bytes else return
            written = 0
            deadline = monotime () + 10sec
            if !send s.out (encode quic.Header { op = quic.Interrupt }) then return
            if let data = recv s.inbox then reply = data else return
          }
        }
        let now, size = quic.readreply quic.WaitRead reply r.pending
        status = now
        count = size
      }
      if status != quic.Ok && status != quic.Again then return
      r.begin = 0
      r.end = count
    }
  }
}
