-- Run suspending edits in Home's existing after-frame turn. Keeping a
-- checker call in each button inlines every wait at every layout site.
type Action = enum#u32 Change#1 | Utc#2 | Save#3 | Recreate#4 | Replace#5 | Paint#6 | Literal#7 | Apply#8 | SaveColors#9 | Duplicate#10 | Copy#11 | Renew#12 | Create#13

type Edit = rec action Action, index int, value u32

global pending opt Edit

fn queue action Action, index int, value u32 = {
  pending = Some (Edit { action, index, value })
  std.ui.again ()
}

fn perform = {
  if let edit = pending then {
    pending = None
    match edit.action {
      Change => clock.change edit.index
      Utc => clock.utc ()
      Save => clock.save ()
      Recreate => clock.recreate ()
      Replace => clock.replace ()
      Paint => appearance.change edit.index edit.value
      Literal => appearance.replace edit.index
      Apply => appearance.use_shown ()
      SaveColors => appearance.save ()
      Duplicate => appearance.duplicate ()
      Copy => { let _ = clip.publish (appearance.whole ()) }
      Renew => appearance.renew document.Save
      Create => appearance.renew document.Create
    }
  }
}
