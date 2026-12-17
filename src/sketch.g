const APP App = App { name = "Sketch", about = "Draw with colored pens and pick up where you left off", main = prog main }

persist paper buffer drawing.Stroke

-- Borrow the growing root only for the append. The drawing loop
-- can suspend while waiting for a gesture or a subscriber.
fn append s drawing.Stroke = push paper s

fn keep edits rchan drawing.Edit, joins rchan drawing.Join = {
  drawing.serve edits joins paper.len (drawing.nochecks ()) { lo hi =>
    copy paper[lo..hi]
  } { s =>
    append s
  } { _ =>
    commit paper
    true
  }
}

fn main startup std.start.Grants = {
  var grants = startup
  let out = grants.sceneout
  let inbox = grants.scenein
  let edit, edits = channel drawing.Edit
  let join, joins = channel drawing.Join
  var book = drawing.Book { edit, join }
  let _ = spawn coro keep edits joins
  named View { try out, try inbox, drawing.open (ref book) false }
}

-- Pin this entry so the file selects its reader, owner and view together.
type OpenFile = rec grant std.fs.Session, selected std.session.Record, ready wchan file.Ready

fn open_file request OpenFile = {
  use std.fs
  var input = request
  let selected = input.selected
  var s = fs.Session { input.grant.tx, input.grant.rx, false }
  var paper = buffer drawing.Stroke
  let r = fs.lookup s selected.target.file
  var status = r.status
  if status == fs.Ok then {
    status = file.restore (ref s) r selected (ref paper)
    let closed = fs.close s r.file 0 { }
    if status == fs.Ok then status = closed.status
  }
  if status != fs.Ok then {
    let _ = send input.ready file.Ready { status = status }
    return
  }
  let edit, edits = channel drawing.Edit
  let join, joins = channel drawing.Join
  let check, checks = channel file.Check
  if !send input.ready file.Ready { fs.Ok, Some edit, Some join, Some check, prog named } then return
  file.keep s selected paper edits joins checks
}

-- A view needs only a scene connection and the owner's stream.
type View = rec out wchan std.scene.Msg, inbox rchan std.scene.Msg, subscription drawing.Drawing

fn named resources View = {
  var v = resources
  let w = std.ui.windowon (clone v.out) (clone v.inbox)
  client.run w (ref v.subscription)
}
