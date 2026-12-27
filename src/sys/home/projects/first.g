-- What a new project starts with: a window that says hello, and the hash of
-- the library its files may use. A project keeps the version it was made
-- with, so an update of Garden changes nothing in it. Source reads both
-- (docs/source.md, "A directory selection").
const APP str = "-- A window of your own. Change what it says.\nfn main start std.start.Grants = {\n  use std.ui\n  var grants = start\n  var w = ui.window (ref grants)\n  loop {\n    if ui.due () then ui.frame (ref w) { view () } else ui.handle (try recv w.inbox)\n  }\n}\n\nfn greeting -> str = \"Hello\"\n\nconst SIZE int = 32\n\nconst PAPER u64 = 0x3C003C003C003C00\nconst INK u64 = 0x3C00236523652365\n\nfn view = {\n  use std.ui\n  ui.box { w = ui.FILL, h = ui.FILL, across = ui.Center, along = ui.Center, color = PAPER } {\n    ui.label (greeting ()) INK SIZE true\n  }\n}\n"

-- What a project's files may use: every name in here, and what those refer
-- to. Nothing calls it. Its source hash is the one line a project needs.
fn library start std.start.Grants, field ref std.ui.Field, text view byte = {
  use std.ui
  var grants = start
  var w = ui.window (ref grants)
  ui.again ()
  if ui.due () then ui.frame (ref w) {
    ui.box { w = ui.FILL, along = ui.Center } {
      ui.title "" 0
      ui.para "" 0
      ui.text "" 0
      ui.label "" 0 0 false
      ui.rect { h = 1 }
    }
    ui.list 1 { h = ui.FILL } 1 1 { i =>
      ui.press i { row = true } { p => if p.clicked then ui.again () }
    }
    let _ = ui.field 2 (ref field) text { w = ui.FILL } 0
  } else select {
    recv w.inbox m => ui.handle (try m)
    until (monotime () + 1sec) => ui.again ()
  }
}

fn bindings -> buffer 256 byte = {
  var out = buffer 256 byte
  for b in "G1\nsys.home.projects.first.library " { push out b }
  for b in fs.shared.hex (sourceof library) { push out b }
  push out 10
  out
}

-- Both files go into Main. A file that is there already stays, so a start
-- that was cut short can be done again.
fn write root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let status, grant = fs.branch root fs.MAIN
  if status != fs.Ok then return status
  var s = try grant
  let names = bindings ()
  let first = file (ref s) "bindings" names
  if first != fs.Ok then return first
  file (ref s) "app.g" APP
}

fn file s ref std.fs.Session, name str, text str -> std.fs.Status = {
  use std.fs
  let f = fs.open s name (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  if f.status == fs.Occupied then return fs.Ok
  if f.status != fs.Ok then return f.status
  var offset = 0
  var wrote = fs.Ok
  while wrote == fs.Ok && offset < text.len {
    let status, n = fs.write s f.file offset text[offset..text.len]
    wrote = status
    offset = offset + n
  }
  let done = fs.close s f.file (if wrote == fs.Ok then fs.SYNC else fs.DISCARD) (std.session.request ())
  if wrote == fs.Ok then done.status else wrote
}
