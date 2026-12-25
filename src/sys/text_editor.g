-- The caller supplies a session rooted at the selected file. Closing a
-- window is a request so the editor can keep an unsaved draft alive.
type Open = rec
  grant std.fs.Session,
  target std.fs.FileRef,
  name buffer 255 byte,
  out wchan std.scene.Msg,
  inbox rchan std.scene.Msg,
  close rchan bool

global name buffer 255 byte
global status std.fs.Status
global focus bool = true
global closing bool
global quit bool
global check bool
global write bool

fn main request Open = {
  use std.ui std.fs
  var q = request
  name = q.name
  document.target = q.target
  var s = fs.Session { q.grant.tx, q.grant.rx, false }
  var w = ui.windowon (clone q.out) (clone q.inbox)
  status = document.refresh (ref s)
  loop {
    if ui.due () then {
      ui.frame (ref w) { screen () }
      if quit then return
      if write then {
        status = document.save (ref s)
        write = false
        check = status == fs.Conflict
        ui.again ()
      }
      if check then {
        status = document.refresh (ref s)
        check = false
        ui.again ()
      }
    } else if closing && !ui.inflight && !document.dirty () then return else select {
      recv w.inbox m => ui.handle (try m)
      recv q.close message => {
        let _ = try message
        closing = true
        ui.again ()
      }
    }
  }
}

const INK u64 = 0x3C00000000000000
const PAPER u64 = 0x3C003C003C003C00
const FOG u64 = 0x3C003B1A3B1A3B1A
const DIM u64 = 0x3C00305730573057

fn button key int, label str, primary bool -> bool = {
  let hit = std.ui.press key { row = true, h = 28, padx = 12, across = std.ui.Center, radius = 6, color = (if primary then INK else PAPER) } {
    std.ui.text label (if primary then PAPER else INK)
  }
  hit.clicked
}

fn message -> str = {
  use std.fs
  match status {
    fs.Missing | fs.Denied => "File removed or access lost. Reopen from the owner."
    fs.Conflict => "Conflicting versions. Check the file again."
    fs.Invalid => "Expected UTF-8 text with LF line endings."
    fs.Full => "Out of space or file exceeds 4096 bytes."
    fs.Offline => "Disconnected. Reopen to verify the saved version."
    fs.Ok => ""
    _ => "File unavailable. Check again before saving."
  }
}

-- The window has no desktop clipboard grant. Keep copy, cut and paste
-- private to this editor, including across a reload.
global clipboard buffer document.LIMIT byte

fn edit = {
  use std.ui
  if focus then {
    ui.grab ()
    focus = false
  }
  let _ = ui.latin.field 1 (ref document.field) document.text { w = ui.FILL, h = ui.FILL, pad = 14, color = PAPER, radius = 6 } INK "Empty file" DIM (ui.latin.medium ()) { op _ bytes =>
    if op == ui.edit.PASTE then {
      let e = ref ui.edit.ed
      if clipboard.len == 0 || !ui.edit.takes (ui.min e.head e.anchor) (ui.max e.head e.anchor) clipboard then return false
      return ui.paste (ref document.field) document.text clipboard
    }
    trim clipboard
    for b in bytes { push clipboard b }
    true
  }
}

fn screen = {
  use std.ui
  var shortcut = false
  for i in 0..ui.keyn {
    let key = ui.keyevents[i]
    if key.modifiers == std.scene.MOD_META && key.logical == u32 "s"[0] then shortcut = true
  }
  ui.box { w = ui.FILL, h = ui.FILL, gap = 10, pad = 12, color = FOG } {
    ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
      ui.box { w = ui.FILL } { ui.cut name INK ui.Start }
      if button 2 "Check" false then check = true
      if document.dirty () && !document.changed && button 3 "Save" true then write = true
    }
    if document.loaded then {
      let before = document.dirty ()
      edit ()
      if shortcut && document.dirty () && !document.changed then write = true
      if before != document.dirty () then ui.again ()
    }
    if status != std.fs.Ok then ui.para (message ()) INK
    if document.changed && status == std.fs.Ok then {
      ui.text "Newer file" INK
      ui.box { w = ui.FILL, maxh = ui.max 32 (ui.winh / 4), scroll = true, pad = 10, color = PAPER } {
        if document.incoming.len == 0 then ui.text "Empty file" DIM else ui.para document.incoming INK
      }
      ui.box { row = true, gap = 8 } {
        if button 4 "Discard draft" false then document.accept ()
        if button 5 "Keep draft" false then {
          document.keep ()
          ui.again ()
        }
      }
    }
    if closing && document.dirty () then {
      ui.para "Discard unsaved changes?" INK
      ui.box { row = true, gap = 8 } {
        if button 6 "Cancel" true then {
          closing = false
          ui.again ()
        }
        if button 7 "Discard" false then quit = true
      }
    } else if document.loaded then {
      ui.text (if document.field.len == document.LIMIT then "4096 byte limit reached" else if document.dirty () then "Unsaved changes" else if status == std.fs.Ok && !document.changed then "Saved" else "Last read version") DIM
    }
  }
}
