-- A save after the trial began can contain new strokes. Ask the exact
-- tested opener to read a disposable copy before offering to update.
-- This check never gives the candidate access to the original.
const CHECK str = "Update Check"

fn probe root ref std.fs.Root, record std.session.Record -> std.fs.Status = {
  use std.fs
  let status, grant = fs.subtree root record.target.file
  if status != fs.Ok then return status
  let ready, answer = channel fs.Status
  let views, requests = channel std.open_file.View
  let saves, checks = channel std.open_file.Save
  let args = std.open_file.OpenFile { try grant, record, ready, requests, checks }
  if let entry = take (ref preparer) then {
    let started = spawn prog entry args
    preparer.entry = Some entry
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

fn check s ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let file = fs.lookup s trial.origin.id
  if file.status != fs.Ok then return file.status
  let checked, record = inspect s file
  trial.reviewed = record
  var status = checked
  if checked == fs.Ok then {
    if record.target.file != trial.origin.id || !std.ap.equal record.target.filesystem disk.id || !std.ap.equal record.entry trial.origin.program then {
      status = fs.Conflict
    } else {
      if !fs.same trial.origin.revision record.revision then status = verify s root file
      if status == fs.Ok then thumbnail s file
    }
  }
  let _ = fs.close s file.file 0 { }
  status
}

fn verify s ref std.fs.Session, root ref std.fs.Root, file std.fs.Result -> std.fs.Status = {
  let clear = erase s CHECK 0
  if clear != std.fs.Ok then return clear
  let made, record = std.session.snapshot s CHECK trial.hash (std.session.request ()) (Some file)
  if made != std.fs.Ok then return made
  let result = probe root record
  let removed = erase s CHECK record.target.file
  if removed != std.fs.Ok then removed else result
}

fn thumbnail s ref std.fs.Session, file std.fs.Result = {
  files.preview.memory = None
  files.inspected = 0
  let n = load int file.info.descriptor 8
  if n < std.session.SIZE || n > sketch.reconcile.MAX then return
  var result = std.fs.maprange s file.file 0 n
  if result.status != std.fs.Ok || result.count != n then return
  if let memory = result.memory then {
    let bytes = map slice byte memory
    if bytes.len >= n && sketch.reconcile.valid bytes[0..n] trial.origin.program then files.preview.memory = sketch.reconcile.preview bytes[0..n] ""
  }
}

-- Recheck the identity, original pin and exact reviewed content.
-- Conditional replace also protects the gap between lookup and close.
fn replace s ref std.fs.Session, request std.fs.RequestId -> std.fs.Status, std.fs.FileInfo = {
  use std.fs
  let file = fs.lookup s trial.origin.id
  if file.status != fs.Ok then return file.status, fs.FileInfo { }
  let checked, record = inspect s file
  var status = checked
  var receipt = fs.FileInfo { }
  if checked == fs.Ok then {
    status = fs.Conflict
    if matches record trial.reviewed then {
      let writer = fs.replace s record.target record.revision
      let result, saved = std.session.publish s writer trial.hash request (Some file)
      status = result
      receipt = fs.FileInfo { filesystem = saved.target.filesystem, file = saved.target.file, revision = saved.revision }
    }
  }
  let _ = fs.close s file.file 0 { }
  status, receipt
}
