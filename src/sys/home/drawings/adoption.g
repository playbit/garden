-- A save after the trial began can contain new strokes. Ask the exact
-- tested opener to read a disposable copy before offering to update.
-- This check never gives the candidate access to the original.
const CHECK str = "Update Check"

fn probe root ref std.fs.Root, record std.session.Record, opener ref Service -> std.fs.Status = {
  use std.fs
  let status, grant = fs.subtree root record.target.file
  if status != fs.Ok then return status
  let ready, answer = channel fs.Status
  let views, requests = channel std.open_file.View
  let saves, checks = channel std.open_file.Save
  let args = std.open_file.OpenFile { try grant, record, ready, requests, checks }
  if let entry = take opener then {
    let started = spawn prog entry args
    opener.entry = Some entry
    if let child = started then {
      let result = select {
        recv answer reply => if let r = reply then r else fs.Offline
        until (monotime () + 15sec) => fs.Busy
      }
      drop views
      drop saves
      drop child
      return result
    }
  }
  fs.Unavailable
}

fn check s ref std.fs.Session, root ref std.fs.Root, expected std.session.Record, entry arr 32 byte, opener ref Service, batch bool -> std.fs.Status = {
  use std.fs
  let file = fs.lookup s expected.target.file
  if file.status != fs.Ok then return file.status
  let checked, record = inspect s file
  var status = checked
  if checked == fs.Ok then {
    if !batch then trial.reviewed = record
    let changed = !fs.same record.revision expected.revision
    if record.target.file != expected.target.file || !std.ap.equal record.target.filesystem expected.target.filesystem || !std.ap.equal record.entry expected.entry || batch && changed then {
      status = fs.Conflict
    } else {
      if batch || changed then status = verify s root file entry opener
      if !batch && status == fs.Ok then thumbnail s file trial.origin.program
    }
  }
  let closed = fs.close s file.file 0 { }
  if status == fs.Ok then closed.status else status
}

fn verify s ref std.fs.Session, root ref std.fs.Root, file std.fs.Result, entry arr 32 byte, opener ref Service -> std.fs.Status = {
  let clear = erase s CHECK 0
  if clear != std.fs.Ok then return clear
  let made, record = std.session.snapshot s CHECK entry (std.session.request ()) (Some file)
  if made != std.fs.Ok then return made
  let result = probe root record opener
  let removed = erase s CHECK record.target.file
  if removed != std.fs.Ok then removed else result
}

fn thumbnail s ref std.fs.Session, file std.fs.Result, program arr 32 byte = {
  files.preview.memory = None
  files.inspected = 0
  let n = load int file.info.descriptor 8
  if n < std.session.SIZE || n > sketch.reconcile.MAX then return
  var result = std.fs.maprange s file.file 0 n
  if result.status != std.fs.Ok || result.count != n then return
  if let memory = result.memory then {
    let bytes = map slice byte memory
    if bytes.len >= n && sketch.reconcile.valid bytes[0..n] program then files.preview.memory = sketch.reconcile.preview bytes[0..n] ""
  }
}

-- Recheck the identity, original pin and exact reviewed content.
-- Conditional replace also protects the gap between lookup and close.
fn replace s ref std.fs.Session, request std.fs.RequestId, expected std.session.Record, entry arr 32 byte -> std.fs.Status, std.fs.FileInfo = {
  use std.fs
  let file = fs.lookup s expected.target.file
  if file.status != fs.Ok then return file.status, fs.FileInfo { }
  let checked, record = inspect s file
  var status = checked
  var receipt = fs.FileInfo { }
  if checked == fs.Ok then {
    status = fs.Conflict
    if matches record expected then {
      let writer = fs.replace s record.target record.revision
      let result, saved = std.session.publish s writer entry request (Some file)
      status = result
      receipt = fs.FileInfo { filesystem = saved.target.filesystem, file = saved.target.file, revision = saved.revision }
    }
  }
  let _ = fs.close s file.file 0 { }
  status, receipt
}

-- Batch review never borrows a running trial's entry or a live owner's
-- grant. Each probe receives a fresh disposable copy of this exact save.
fn review s ref std.fs.Session, root ref std.fs.Root, batch bool -> std.fs.Status = {
  use std.fs std.ui
  let plan = updates.get (files.bywindow files.requester)
  if batch && plan.phase != updates.Preparing then return fs.Invalid
  var opener = Service { }
  if batch then {
    opener.entry = files.takeprogram (ref files.prepared)
    if opener.entry then { } else return fs.Unavailable
    plan.phase = updates.Applying
    ui.again ()
  } else opener.entry = take (ref preparer)
  let entry = if batch then plan.target.hash else trial.hash
  for i in 0..(if batch then plan.items.len else 1) {
    var expected = std.session.Record { fs.FileRef { disk.id, trial.origin.id }, trial.origin.revision, trial.origin.program }
    if batch then {
      if plan.stopped then break
      if !plan.items[i].checked then continue
      expected = plan.items[i].record
    }
    var result = if batch && (updates.reason plan (ref plan.items[i])).len > 0 then fs.Conflict else check s root expected entry (ref opener) batch
    if !batch then {
      preparer.entry = take (ref opener)
      return result
    }
    if plan.stopped then break
    if result == fs.Ok then result = update s expected entry
    plan.items[i].result = result
    plan.items[i].attempted = true
    plan.attempted = plan.attempted + 1
    if result == fs.Ok then plan.updated = plan.updated + 1
    ui.again ()
  }
  fs.Ok
}

fn update s ref std.fs.Session, expected std.session.Record, entry arr 32 byte -> std.fs.Status = {
  use std.fs
  if files.attached (files.personal expected.target.file) >= 0 then return fs.Busy
  let request = std.session.request ()
  if request.client == 0 then return fs.Unavailable
  let status, receipt = replace s request expected entry
  if status != fs.Ok then return status
  if receipt.file != expected.target.file || !std.ap.equal receipt.filesystem expected.target.filesystem then return fs.Conflict
  fs.Ok
}
