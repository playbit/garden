-- Keep the review with its browser. Never interpret a checked row as an
-- index into a newer directory listing, even after switching windows.
type Phase = enum#u32 Closed#0 | Reading#1 | Choosing#2 | Preparing#3 | Applying#4 | Finished#5

type Item = rec
  record std.session.Record,
  name buffer 255 byte,
  conflict bool,
  checked bool,
  attempted bool,
  result std.fs.Status

type Plan = rec
  phase Phase,
  target programs.Version,
  single int,
  items buffer files.LIMIT Item,
  stopped bool,
  attempted int,
  updated int,
  problem std.fs.Status

global plans arr files.BROWSERS Plan

fn get pane ref files.Browser -> ref Plan = ref plans[frame.FILES - pane.window]

fn begin pane ref files.Browser, target programs.Version, single int = {
  if !files.ready () || pane.editing != files.Browse then return
  plans[frame.FILES - pane.window] = Plan { phase = Reading, target = target, single = single }
  files.ask pane files.CheckDrawings
}

fn same item ref Item -> bool = {
  let i = files.findfile item.record.target.file
  if i < 0 then return false
  let row = ref files.rows[i]
  !row.desktop && !row.conflict && std.fs.same row.revision item.record.revision && std.ap.equal row.program item.record.entry
}

fn reason plan ref Plan, item ref Item -> str = {
  if item.conflict then return "Resolve conflict"
  if std.ap.equal item.record.entry plan.target.hash then return "Already current"
  if !programs.known item.record.entry then return "Review separately"
  if files.attached (files.personal item.record.target.file) >= 0 then return "Open · Close first"
  if !same item then return "Changed · Review again"
  ""
}

fn finished pane ref files.Browser, status std.fs.Status = {
  let plan = get pane
  plan.problem = status
  if plan.phase == Reading && status == std.fs.Ok then {
    for i in 0..files.split () {
      let row = ref files.rows[i]
      if plan.single != 0 && plan.single != row.id then continue
      let record = std.session.Record { std.fs.FileRef { drawings.disk.id, row.id }, row.revision, row.program }
      push plan.items Item { record = record, name = row.name, conflict = row.conflict }
    }
    plan.phase = Choosing
    if plan.single != 0 && plan.items.len == 1 then plan.items[0].checked = (reason plan (ref plan.items[0])).len == 0
  } else plan.phase = Finished
  std.ui.again ()
}

fn close pane ref files.Browser = {
  (get pane).phase = Closed
  std.ui.again ()
}

fn keys pane ref files.Browser = {
  use std.ui
  for i in 0..ui.keys () {
    let event = ui.keyevents[i]
    if event.logical == ui.KEY_ESC then {
      ui.used (i + 1)
      close pane
    } else if event.modifiers == std.scene.MOD_META && event.logical == 119 then frame.close pane.window
  }
}

fn count plan ref Plan -> int = {
  var n = 0
  for i in 0..plan.items.len { if plan.items[i].checked then n = n + 1 }
  n
}

fn outcome item ref Item -> str = {
  use std.fs
  if !item.attempted then return "Skipped"
  match item.result {
    fs.Ok => "Updated"
    fs.Conflict | fs.Stale | fs.Missing => "Changed · Skipped"
    fs.Busy => "In use · Skipped"
    fs.Full => "Storage full"
    fs.Denied => "Access denied"
    fs.Offline => "Check the saved version"
    _ => "Could not update"
  }
}

fn row pane ref files.Browser, i int, w int = {
  use std.ui
  let plan = get pane
  let item = ref plan.items[i]
  let why = reason plan item
  let enabled = plan.phase == Choosing && files.ready () && why.len == 0
  let note = if plan.phase == Finished && item.checked then outcome item else if plan.phase == Applying && item.checked then if item.attempted then outcome item else "Pending" else if why.len > 0 then why else "Closed"
  let p = ui.press (1100 + i) { w = ui.FILL, h = 83, row = true, padx = 8, gap = 12, across = ui.Center, radius = 5, hover = (if enabled then look.colors.hover else 0) } {
    if plan.single == 0 && plan.phase == Choosing then ui.box { w = 16, h = 16, radius = 3, border = 0.75, bordercolor = (if enabled then look.colors.faint else look.colors.outline), color = (if item.checked && enabled then look.colors.strong else look.colors.window), along = ui.Center, across = ui.Center } {
      if item.checked && enabled then look.icon ui.icons.Checkmark look.colors.accenttext
    }
    if w >= 380 then {
      let idx = files.findfile item.record.target.file
      let revision = if idx >= 0 && item.attempted && item.result == std.fs.Ok then files.rows[idx].revision else item.record.revision
      pictures.show item.record.target.file revision 64
    }
    ui.box { w = ui.FILL, gap = 6 } {
      let idx = files.findfile item.record.target.file
      if idx >= 0 && data.same item.name files.rows[idx].name then files.filename idx look.colors.text else files.caption (look.num "Drawing " item.record.target.file) look.colors.text
      let hash = if item.result == std.fs.Ok && item.attempted then plan.target.hash else item.record.entry
      if std.ap.equal hash (arr 32 byte) then files.caption "Unknown revision" look.colors.quiet else programs.saved hash
      if w < 440 then files.caption note look.colors.quiet
    }
    if w >= 440 then ui.label note look.colors.quiet 11 false
  }
  files.rule ()
  if enabled && p.clicked then {
    item.checked = !item.checked
    ui.again ()
  }
}

fn view pane ref files.Browser, w int = {
  use std.ui
  let plan = get pane
  if plan.phase == Choosing && files.ready () then {
    for i in 0..plan.items.len {
      let item = ref plan.items[i]
      if item.checked && (reason plan item).len > 0 then item.checked = false
    }
  }
  let reverting = std.ap.equal plan.target.hash files.source
  let context = plan.single == 0 && pane.height >= 620 && w >= 430 && plan.phase == Choosing && programs.known plan.target.hash
  if context then {
    programs.versions pane true
    files.rule ()
  }
  ui.box { w = ui.FILL, pad = 18, gap = 10 } {
    if context then ui.box { row = true, w = ui.FILL, gap = 10, across = ui.Center } {
      ui.title "Which drawings should change?" look.colors.text
      ui.cutat (programs.title plan.target) look.colors.quiet ui.End (ui.latin.medium ()) (11 * 64)
      ui.label (look.short (std.base58.encode plan.target.hash)) look.colors.quiet 11 false
    } else {
      ui.title (if plan.phase == Finished then "Review results" else if plan.single != 0 then "Revert this drawing to Original?" else "Which drawings should change?") look.colors.text
      ui.box { row = true, w = ui.FILL, gap = 10, across = ui.Center } {
        look.icon (if reverting then ui.icons.PencilLine else ui.icons.Branch) look.colors.text
        ui.cuttitle (programs.title plan.target) look.colors.text ui.Start
        ui.label "Target revision" look.colors.quiet 11 false
      }
      ui.cutat (std.base58.encode plan.target.hash) look.colors.quiet ui.Start (ui.latin.medium ()) (11 * 64)
    }
    if plan.phase == Reading then ui.text "Checking saved drawings..." look.colors.quiet else if plan.phase == Finished then {
      if plan.problem != std.fs.Ok then ui.para (if plan.attempted > 0 then "Refresh Personal to check the saved versions." else if plan.problem == std.fs.Unavailable then "Could not prepare this version. No drawings changed." else if plan.problem == std.fs.Busy then "Home is busy. Try again. No drawings changed." else "Could not check Personal. No drawings changed.") look.colors.text
      if plan.attempted > 0 || plan.stopped then {
        var summary = look.num "Updated " plan.updated
        data.add (ref summary) (look.num " of " (count plan))
        data.add (ref summary) (if plan.stopped then " selected. Stopped." else " selected.")
        ui.text summary look.colors.text
      }
    } else if plan.items.len == 0 then ui.para "No drawings to review." look.colors.quiet else if plan.single != 0 then {
      ui.para "Keep the latest artwork. Only this drawing’s program will change." look.colors.quiet
    }
  }
  files.rule ()
  if plan.items.len > 0 then ui.list 955 { w = ui.FILL, h = ui.FILL, maxh = pane.height, padx = 12, pady = 6 } plan.items.len 84 { i =>
    ui.box { w = ui.FILL, h = 84 } { row pane i w }
  }
  if plan.phase == Choosing && plan.single == 0 && plan.items.len > 0 then ui.box { w = ui.FILL, padx = 18, pady = 12 } {
    ui.para "Only selected drawings change. Artwork and your default stay the same. Aliases count once. Close open drawings to include them." look.colors.quiet
  }
}

fn footer pane ref files.Browser = {
  use std.ui
  let plan = get pane
  let n = count plan
  ui.box { w = ui.FILL, row = true, h = 48, across = ui.Center, padx = 12, gap = 8, color = look.colors.chrome } {
    if plan.phase == Applying || plan.phase == Preparing then {
      var text = look.words "Preparing Sketch..."
      if plan.phase == Applying then {
        text = look.num "Checking drawing " (ui.min n (plan.attempted + 1))
        data.add (ref text) (look.num " of " n)
      }
      ui.cut (if plan.stopped then "Stopping..." else text) look.colors.quiet ui.Start
      if !plan.stopped && look.button 957 (if plan.phase == Applying then "Stop" else "Cancel") false then {
        plan.stopped = true
        if files.preparing then {
          files.preparation = None
          files.preparing = None
          files.done (Some std.fs.Ok)
        }
        ui.again ()
      }
    } else {
      ui.rect { w = ui.FILL }
      if plan.phase == Finished then {
        if look.button 958 "Done" true then close pane
      } else if plan.phase == Choosing then {
        if look.button 957 "Cancel" false then close pane else {
          let text = if plan.single != 0 then look.words "Revert Drawing" else if n == 0 then look.words "Update Drawings" else look.num2 n (if n == 1 then " Drawing" else " Drawings")
          var label = buffer 64 byte
          if plan.single == 0 && n > 0 then data.add (ref label) "Update "
          data.add (ref label) text
          if n > 0 && files.ready () then {
            if look.button 958 label true then {
              plan.phase = Preparing
              files.ask pane files.UpdateDrawings
            }
          } else ui.box { h = look.ROW, padx = 8, along = ui.Center, radius = 6, color = look.colors.button } {
            ui.label label look.colors.quiet 11 false
          }
        }
      }
    }
  }
}
