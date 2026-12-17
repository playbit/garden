-- Open the drawing in this cell. Only the view gets a scene connection.
-- Keep the edit and replay protocols private to Sketch.
fn main request std.open_file.OpenFile = {
  use std.fs
  var q = request
  let ready, result = channel file.Ready
  let _ = spawn coro open_file OpenFile { fs.Session { q.grant.tx, q.grant.rx, false }, q.selected, ready }
  var started = try recv result
  if !send q.ready started.status || started.status != fs.Ok then return
  let edit = started.edit
  let join = started.join
  let checks = started.checks
  var owner = file.Owner { drawing.Book { try edit, try join }, try checks, None }
  loop {
    select {
      recv q.views v => if let view = v then {
        var w = view
        let out, updates = channel arr drawing.Stroke 1
        if !send owner.book.join drawing.Join { false, out } then return
        let output = clone w.out
        let inbox = clone w.inbox
        let args = View { output, inbox, drawing.Drawing { clone owner.book.edit, updates } }
        let child = spawn cell named args
        let status = if child then fs.Ok else fs.Full
        if !send w.reply std.open_file.Result { status, child } then return
      } else return
      recv q.saves s => if let save = s then {
        var r = save
        let retry = fs.Session { r.retry.tx, r.retry.rx, false }
        let report = file.check (ref owner) (Some retry)
        let status = if report.status != fs.Ok then report.status else if report.live == report.saved.count then fs.Ok else fs.Busy
        if !send r.reply std.open_file.Saved { status, report.saved.revision } then return
      } else return
    }
  }
}
