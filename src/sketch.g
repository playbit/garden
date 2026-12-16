const APP App = App { name = "Sketch", about = "Draw on a fresh sheet with colored pens", main = prog main }

-- The window and its private drawing have the same lifetime.
fn main startup std.start.Grants = {
  var grants = startup
  let w = std.ui.window (ref grants)
  let edit, edits = channel drawing.Stroke
  let join, joins = channel drawing.Join
  var book = drawing.Book { edit, join }
  let _ = spawn coro drawing.serve edits joins
  client.run w (drawing.open (ref book) false)
}
