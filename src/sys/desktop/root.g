type Services = rec
  source arr 32 byte,
  operator prog rchan gateway.Boot,
  secrets prog rchan vault.Grant,
  clipboard prog cap Mailbox,
  relay prog rchan sys.gpu.Boot

-- Init transfers the two owners once. Subsequent replies acknowledge
-- a shown frame on the current owner's private control Channel.
type Reply = rec display opt cap Display, scene opt cap Memory

-- The installation supplies the data. The selected desktop supplies
-- the program. Keep ownership of its Cell and both device loans.
type Data = enum#u32 Home#1 | Drawings#2

type Start = rec program prog rchan home.Attempt, data Data
type Started = rec owner opt cell, launch opt wchan home.Loans

-- The grant reader goes straight from init to the holder of the Display.
-- The gateway retains its read mapping between attempts.
fn run ready wchan int, source arr 32 byte, request Start, local opt prog rchan llm.Grant = {
  let reply, inbox = channel Reply 1
  let services = Services { source, prog gateway.main, prog vault.main, prog clipboard.main, prog sys.gpu.main }
  try sendraw ready (encode services) reply
  var devices = try recv inbox
  let output = devices.display
  let display = try output
  let writable = devices.scene
  let scene = try writable
  var service = model.start local
  supervise display scene { link first =>
    model.offer (ref service) link first
    let result, started = channel Started 1
    try sendraw ready (encode request) result
    try recv started
  } { owner first =>
    if send ready 2 then {
      model.connect (ref service)
      watch owner (clone ready) (clone inbox) first
    } else std.cell.STOPPED
  }
}

-- Only the delivery of the two loans and the decision to try again
-- belong to the device. The caller connects and watches this attempt.
fn supervise display cap Display, scene cap Memory, start (fn ref home.Model, bool -> Started), connected (fn cell, bool -> int) = {
  var first = true
  loop {
    var link = home.Model { }
    var started = start (ref link) first
    let sender = started.launch
    let launch = try sender
    let running = started.owner
    let owner = try running
    let sent = send launch home.Loans { Some (lend display), Some (lend scene), link }
    drop launch
    var status = std.cell.STOPPED
    if sent then { status = connected owner first } else drop owner
    await display
    await scene
    if status == 0 then return
    if status != std.cell.FAULTED then exit 1
    {
      use std.scene.host
      let bytes = try map scene
      store bytes 0 host.TreeHeader { }
      store bytes host.PICTURE host.Picture { }
    }
    first = false
  }
}

-- Completion before acknowledgement fails this attempt. Returning drops
-- the Cell on a failed send or cancellation, before waiting for the loans.
fn watch owner cell, ready wchan int, inbox rchan Reply, first bool -> int = {
  use std.cell
  select {
    await owner _ => return cell.STOPPED
    recv inbox shown => {
      if let message = shown then {
        var frame = message
        if let _ = frame.display then return cell.STOPPED
        if let _ = frame.scene then return cell.STOPPED
      } else return cell.STOPPED
    }
  }
  if first then {
    if !send ready 1 then return cell.STOPPED
  } else {
    print "desktop: replacement compositor presented its first frame\n"
  }
  if let status = await owner then return status
  cell.STOPPED
}
