const APP App = App { name = "Sketch", about = "Draw with colored pens and pick up where you left off", main = prog main }

persist paper buffer drawing.Stroke

-- Borrow the growing root only for the append. The drawing loop
-- can suspend while waiting for a gesture or a subscriber.
fn append s drawing.Stroke = push paper s

fn keep edits rchan drawing.Edit, joins rchan drawing.Join = {
  drawing.serve edits joins paper.len { lo hi =>
    copy paper[lo..hi]
  } { s =>
    append s
  } {
    commit paper
  }
}

fn main startup std.start.Grants = {
  var grants = startup
  let w = std.ui.window (ref grants)
  let edit, edits = channel drawing.Edit
  let join, joins = channel drawing.Join
  var book = drawing.Book { edit, join }
  let _ = spawn coro keep edits joins
  client.run w (drawing.open (ref book) false)
}
