-- One comparison at a time. The branch may keep changing while the
-- running trial and any kept drawing retain the exact tested entry.
type Dialog = enum#u32 Closed#0 | Choose#1 | Keep#2 | Discard#3 | Failed#4

global phase Dialog
global branch buffer 64 byte
global hash arr 32 byte
global origin files.Entry
global title buffer 512 byte
global slot int = -1
global file int
global arrange bool
global prior frame.Window
global cancelled bool
global starting bool
global cleanup std.fs.Status
global message buffer 512 byte
global field std.ui.Field
global input arr 255 byte
global grab bool

fn modal -> bool = phase != Closed
fn owns i int -> bool = slot >= 0 && i == slot && files.sheets[i].original == file

-- While the preparation task waits on its private reply, leave the file
-- worker free for Open, Close and Save. Only the snapshot uses the worker.
global job opt task int

global results opt rchan int
global waiting bool

fn preparing -> bool = waiting || files.busy && files.pending == files.StartTrial

fn resolve service wchan arr byte, entry arr 32 byte, notify wchan int -> int = {
  let status, prepared = drawings.request service entry
  drawings.preparer.entry = prepared
  let _ = send notify status
  status
}

fn prepare = {
  if cancelled then return std.ui.again ()
  let port = drawings.writer (ref drawings.preparer)
  if let service = port then {
    waiting = true
    let notify, replies = channel int 1
    results = Some replies
    job = Some (spawn coro resolve service hash notify)
  } else fail "Preparation is unavailable in this Garden."
}

fn ready result opt int = {
  job = None
  results = None
  let status = if let r = result then r else -1
  if status != 0 then {
    waiting = false
    fail "The program could not be prepared. Check that Sketch accepts a drawing and its source is available."
  }
}

fn advance = {
  if !waiting || files.busy then return
  if job then return
  waiting = false
  files.trialrequest files.StartTrial
}

fn button p ref revision.Page = {
  if preparing () && data.same branch p.branch then {
    std.ui.text (if starting then "Opening..." else if cancelled then "Cancelling..." else "Preparing...") look.GREY
    if !starting && !cancelled && look.button 17 "Cancel" false then {
      cancelled = true
      if waiting then {
        waiting = false
        job = None
        results = None
        drawings.preparer.entry = None
      }
      std.ui.again ()
    }
  } else if file != 0 then {
    if look.button 18 "Show Trial" false then {
      if owns slot && files.sheets[slot].scene != 0 then frame.open (frame.SHEET - slot) else interrupted ()
    }
  } else if !preparing () && files.ready () && look.button 18 "Try Privately..." true then revision.ask p revision.Testing
}

fn choose p ref revision.Page, entry arr 32 byte = {
  if preparing () || !files.ready () || file != 0 || modal () then return revision.tell p "Finish the current operation before starting a trial."
  branch = p.branch
  hash = entry
  origin = files.Entry { id = p.file }
  files.trialrequest files.ChooseTrial
}

fn fail text str = {
  trim message
  data.addtext (ref message) text
  phase = Failed
  std.ui.again ()
}

fn restore = {
  let i = frame.index prior.id
  if prior.id <= frame.SHEET && i >= 0 && files.sheets[frame.SHEET - prior.id].original == origin.id then frame.stack[i] = prior
  prior = frame.Window { }
  slot = -1
  file = 0
}

fn interrupted = {
  phase = Discard
  trim message
  data.addtext (ref message) "The trial stopped unexpectedly."
  std.ui.again ()
}

fn finished action files.Action, status std.fs.Status = {
  use std.fs
  std.ui.again ()
  if action == files.ChooseTrial && status == fs.Ok then {
    let j = files.original origin.id
    origin = files.Entry { }
    if j >= 0 && eligible files.rows[j] then origin = files.rows[j]
    phase = Choose
    return
  }
  if action == files.StartTrial then {
    drawings.preparer.entry = None
    if status == fs.Ok then {
      slot = files.working
      file = files.sheets[slot].original
      arrange = true
      frame.open (frame.SHEET - slot)
      return
    }
    if cancelled then return
  }
  if action == files.KeepTrial || action == files.DiscardTrial then {
    if status == fs.Ok || files.committed then {
      restore ()
      if action == files.KeepTrial && cleanup != fs.Ok then {
        if status == fs.Ok then frame.open (frame.SHEET - files.working)
        if cleanup == fs.Full then return fail "The copy was saved in Drawings. Storage is full, so Home could not remove the temporary drawing."
        return fail "The copy was saved in Drawings. Home could not remove the temporary drawing and will retry before the next trial."
      }
      if status != fs.Ok then return fail "The copy was saved. Reopen it from Drawings."
      if action == files.KeepTrial then frame.open (frame.SHEET - files.working) else revision.reopen branch
      return
    }
    if action == files.KeepTrial && status == fs.Invalid then return fail "The trial did not save a drawing with the tested program. The copy was not published."
    if action == files.KeepTrial && status == fs.Busy then return fail "The trial did not finish saving. Try keeping it again or discard the trial."
    if action == files.KeepTrial && status == fs.Occupied then {
      phase = Keep
      grab = true
      trim message
      data.addtext (ref message) "That name is taken. Choose another."
      return
    }
  }
  fail (match status {
    fs.Unavailable => "Could not prepare this revision as a drawing program. Check its entry and local availability."
    fs.Conflict => "The drawing changed. Choose Try Privately again to use its latest saved revision."
    fs.Full => "No room for the trial. Close a drawing or free some storage."
    fs.Busy => if action == files.StartTrial && starting then "The trial did not open. Check the program and try again." else "Finish the current stroke and try again."
    fs.Invalid => "This program could not read the saved drawing. Try a blank drawing."
    _ => "Could not complete the trial operation. Check that the drawing is available."
  })
}

fn eligible row files.Entry -> bool = !row.desktop && !row.conflict && !std.ap.equal row.program (arr 32 byte)

fn discard = {
  if files.busy then return
  phase = Discard
  trim message
  std.ui.again ()
}

fn keep = {
  if files.busy then return
  var name = buffer 512 byte
  data.addtext (ref name) (if origin.id == 0 then "Drawing" else origin.name)
  data.addtext (ref name) " Copy"
  field = std.ui.Field { }
  let _ = std.ui.set (ref field) input (if name.len > 255 then "Drawing Copy" else name)
  field.anchor = 0
  grab = true
  trim message
  phase = Keep
  std.ui.again ()
}

fn dismiss = {
  phase = Closed
  std.ui.letgo ()
  std.ui.again ()
}

fn confirm = {
  if phase == Keep then {
    let name = input[0..field.len]
    var valid = name.len > 0 && !data.same name "." && !data.same name ".."
    for c in name { if c == 47 || c < 32 then valid = false }
    if !valid then {
      trim message
      data.addtext (ref message) "Use one name without a slash."
      return
    }
    trim files.name
    for c in name { push files.name c }
    files.trialrequest files.KeepTrial
  } else if phase == Choose then {
    trim title
    data.addtext (ref title) (if origin.id == 0 then "Blank drawing" else origin.name)
    data.addtext (ref title) "   ·   Private Trial"
    cancelled = false
    starting = false
    files.busy = true
    files.committed = false
    files.pending = files.StartTrial
    if !real.queue real.AskOnDemand (-1) "" (fs.shared.hex hash) "" then {
      dismiss ()
      return files.done (Some std.fs.Unavailable)
    }
  } else files.trialrequest files.DiscardTrial
  dismiss ()
}

fn row i int, item files.Entry = {
  use std.ui
  let selected = item.id == origin.id
  let blank = item.id == 0
  let r = ui.press (20 + i) { w = ui.FILL, row = true, h = 54, padx = 10, gap = 12, across = ui.Center, color = (if selected then look.WHITE else look.PAPER), hover = look.LIGHTGREY, radius = 5 } {
    ui.box { w = 38, h = 38, color = look.WHITE, across = ui.Center, along = ui.Center, border = 0.5, bordercolor = look.OUTLINE } {
      if !blank then ui.icon ui.icons.File false
    }
    ui.box { w = ui.FILL, gap = 4 } {
      if blank then ui.cuttitle "Blank drawing" look.BLACK ui.Start else if files.shorten[i] then files.filename i look.BLACK else ui.cuttitle item.name look.BLACK ui.Start
      ui.label (if blank then "No source drawing" else "Personal   ·   Last saved revision") look.GREY 11 false
    }
    ui.icon ui.icons.ChevronRight false
  }
  if r.clicked then {
    origin = item
    ui.again ()
  }
}

fn dialog = {
  use std.ui
  for i in 0..ui.keyn {
    if ui.keyevents[i].logical == ui.KEY_ESC then {
      ui.used (i + 1)
      dismiss ()
      return
    }
  }
  ui.press 689 { overlay = true, w = ui.FILL, h = ui.FILL, across = ui.Center, along = ui.Center, color = look.HOVER } {
    ui.box { w = ui.min 526 ui.winw, radius = 5, clip = true, color = look.PAPER, shadow = 24, shadowy = 12, shadowcolor = look.PRESS, border = 0.5, bordercolor = look.OUTLINE } {
      ui.box { w = ui.FILL, h = 24, along = ui.Center, across = ui.Center, color = look.TITLE } {
        ui.title (if phase == Keep then "Keep as Copy" else if phase == Discard then "Discard Trial" else "Try Privately") look.BLACK
      }
      ui.box { w = ui.FILL, pad = 20, gap = 16 } {
        var submit = false
        var action = look.words "Try Blank Drawing"
        if phase == Choose then {
          var heading = look.words "Test "
          data.add (ref heading) (programs.pretty branch)
          files.heading heading
          ui.label (std.base58.encode hash) look.BLACK 11 false
          ui.text "Start from" look.GREY
          var choices = buffer files.LIMIT int
          for i in 0..files.split () { if eligible files.rows[i] then push choices i }
          let count = choices.len + 1
          ui.list 690 { w = ui.FILL, h = ui.min (ui.max 54 (ui.winh - 280)) (ui.min 216 (count * 54)) } count 54 { j =>
            if j == choices.len then row files.LIMIT ({ }) else row choices[j] files.rows[choices[j]]
          }
          ui.para "Only the saved picture is copied. The trial cannot edit the original." look.GREY
          if origin.id != 0 then {
            action = look.words (if origin.name.len > 30 then "Try Drawing" else "Try ")
            if origin.name.len <= 30 then data.add (ref action) origin.name
          }
        } else if phase == Keep then {
          files.heading "Keep this trial as a private drawing?"
          ui.label (std.base58.encode hash) look.BLACK 11 false
          if grab then {
            ui.grab ()
            grab = false
          }
          submit = ui.latin.field 1 (ref field) input { w = ui.FILL, pad = 6, color = look.WHITE, radius = 3 } look.BLACK "Drawing name" look.GREY (ui.latin.medium ()) { what gesture text =>
            if what == ui.edit.PASTE then clip.sourcepaste gesture
            what != ui.edit.PASTE && clip.publish text
          }
          ui.para "The copy keeps your strokes and the tested program. Other drawings stay on their current versions." look.GREY
          action = look.words "Keep as Copy"
        } else if phase == Discard then {
          files.heading "Discard private test strokes?"
          ui.para "The trial will close and its private strokes will be lost. Your drawings and source branch stay unchanged." look.BLACK
          action = look.words "Discard"
        }
        if phase != Choose && message.len > 0 then ui.para message look.BLACK
        ui.box { w = ui.FILL, row = true, gap = 8, along = ui.End } {
          if look.button 3 (if phase == Failed then "OK" else "Cancel") false then dismiss () else if phase != Failed && (look.button 4 action true || submit) then confirm ()
        }
      }
    }
  }
}

-- Raise the original beneath the trial and restore its geometry when
-- the comparison ends. Never substitute a different sheet in its slot.
fn compare = {
  use std.ui
  arrange = false
  if !owns slot then return
  let other = files.attached origin.id
  let right = frame.SHEET - other
  let j = frame.index right
  let pair = other >= 0 && j >= 0
  let width = ui.min 624 (ui.max 320 ((ui.winw - 72) / 2))
  let height = ui.min (ui.winh - 56) (width + 260)
  let y = frame.BAR + (ui.winh - frame.BAR - height) / 2
  let x = ui.max 8 ((ui.winw - 2 * width - 128) / 2)
  if pair then {
    prior = frame.stack[j]
    frame.bring right
    let original = ref frame.stack[frame.count - 1]
    original.zoom = false
    original.area = frame.area (ui.winw - x - width) y width height
  }
  frame.bring (frame.SHEET - slot)
  frame.stack[frame.count - 1].area = frame.area (if pair then x else (ui.winw - width) / 2) y width height
}

fn panel i int, w int, h int -> int = {
  if file == 0 || !owns i && (origin.id == 0 || files.sheets[i].original != origin.id) || h < 350 || w < 245 then return 0
  if h >= 800 && w >= 460 then 198 else 102
}

-- The controls travel with their sheet, outside the scene and its input
-- region. The small layout keeps room for the paper on a laptop.
fn controls i int, w int, panel int, x f32, y f32 = {
  use std.ui
  let private = owns i
  let large = panel == 198
  let gap = if large then 24 else 12
  let version = std.base58.encode files.sheets[i].entry
  ui.key (5100 + i)
  ui.box { overlay = true, w = w, offsetx = x, offsety = y + f32 gap } {
    ui.press 29 { w = w, h = panel - gap, clip = true, color = look.PAPER, radius = 4, border = 0.5, bordercolor = look.OUTLINE, shadow = 16, shadowy = 7, shadowcolor = look.PRESS } {
      if large then ui.box { w = ui.FILL, h = 24, color = look.TITLE, across = ui.Center, along = ui.Center } {
        ui.title (if private then "Sketch   ·   Trial controls" else "Original drawing") look.MUTED
      }
      ui.box { w = ui.FILL, h = ui.FILL, gap = 10, pad = (if large then 18 else 11) } {
        ui.box { row = true, w = ui.FILL, across = ui.Center, gap = 8 } {
          if large then ui.icon (if private then ui.icons.Branch else ui.icons.File) false
          if large && private then ui.cuttitle (programs.pretty branch) look.BLACK ui.Start else if large then ui.cuttitle "Saved program" look.BLACK ui.Start else ui.cuttitle (if private then "Trial controls" else "Original drawing") look.BLACK ui.Start
          ui.label version[0..ui.min 10 version.len] look.GREY 11 false
        }
        if large then ui.para (if private then "Draw on the paper to test this version. Your strokes stay in the trial." else "This drawing still uses its saved program. Changes here go to the original.") look.BLACK
        ui.rect { h = ui.FILL }
        ui.box { w = ui.FILL, row = true, gap = 8, across = ui.Center } {
          if private then {
            if look.button 21 "Discard..." false then discard ()
            ui.rect { w = ui.FILL }
            if w > 385 && look.button 22 "Show Branch" false then revision.reopen branch
            if look.button 23 "Keep as Copy..." true then keep ()
          } else {
            ui.rect { w = ui.FILL }
            if look.button 24 "Show Session" false then files.home origin.id
          }
        }
      }
    }
  }
}
