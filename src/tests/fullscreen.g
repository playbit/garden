-- Load as a Home2 client. The row consumes horizontal wheel input.
-- Enter with Shift-Command-F. Press the button to return to the rail.
fn main startup std.start.Grants = {
  use std.ui
  var grants = startup
  var w = ui.window (ref grants)
  loop {
    if ui.due () then {
      var restore = false
      ui.frame (ref w) {
        ui.box { w = ui.FILL, h = ui.FILL, color = 0x3C00340030002800 } {
          ui.press 1 { w = ui.FILL, h = 64, along = ui.Center, across = ui.Center, color = 0x3C00300028002000 } { p =>
            ui.title "Exit fullscreen" 0x3C003C003C003C00
            if p.clicked then restore = true
          }
          ui.box { row = true, w = ui.FILL, h = ui.FILL, gap = 8, scroll = true } {
            for i in 0..12 {
              ui.box { w = 200, h = ui.FILL, along = ui.Center, across = ui.Center, color = 0x3C00380036003200 } {
                ui.title (if i == 0 then "Start" else "Column") 0x3C003C003C003C00
              }
            }
          }
        }
      }
      if restore then ui.exitfullscreen (ref w)
    } else ui.handle (try recv w.inbox)
  }
}
