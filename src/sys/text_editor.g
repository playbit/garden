-- The caller supplies two sessions rooted at the selected file. Closing a
-- window is a request so the editor can keep an unsaved draft alive. A file
-- with several saved versions needs one to begin from, and the same goes
-- while the editor is open. A draft stays until the person decides.
-- Models lets the editor rewrite a passage with a language model.
type Ask = rec close bool, begin document.Version, models opt wchan std.llm.Open

-- With check this is a G file, whose numbers get controls (controls.g). The
-- check gets the text and the file's path in its project, since a G file
-- can name what it holds as size.WIDTH. It gets no session.
type Open = rec
  grant std.fs.Session,
  watch std.fs.Session,
  target std.fs.FileRef,
  name buffer 255 byte,
  out wchan std.scene.Msg,
  inbox rchan std.scene.Msg,
  asks rchan Ask,
  check opt cap prog compiler.constants.Start,
  path buffer 255 byte

global name buffer 255 byte
global status std.fs.Status
global focus bool = true
global code bool
global closing bool
global quit bool
global check bool
global write bool
global part int

-- A pending wait owns its own read-only session. Only the window
-- touches the draft. At most one revision and one answer are in flight.
fn observe supplied std.fs.Session, requests rchan std.fs.Token, replies wchan std.fs.Status = {
  var s = supplied
  for revision in requests { if !send replies (std.fs.wait s document.target revision) then return }
}

-- A key for the old field can follow the frame acknowledgement
-- or arrive during the read. Give it the old selection.
fn main request Open = {
  var q = request
  let program = q.check
  run q program
}

fn run request Open, compiler opt P = {
  use std.ui std.fs
  var q = request
  name = q.name
  document.target = q.target
  var s = fs.Session { q.grant.tx, q.grant.rx, false }
  let ask, requests = channel fs.Token 1
  let reply, updates = channel fs.Status 1
  let watch = fs.Session { q.watch.tx, q.watch.rx, false }
  let _ = spawn coro observe watch requests reply
  let want, wanted = channel bool 1
  let done, finished = channel bool 1
  let poke, poked = channel bool 1
  let checking = if let program = compiler then Some (spawn coro controls.checker program q.path wanted done) else None
  code = if checking then true else false
  controls.source = code
  var taken = 0
  var sleeping = false
  var w = ui.windowon (clone q.out) (clone q.inbox)
  select {
    recv q.asks what => asked (try what) (clone poke)
    default => { }
  }
  status = document.refresh (ref s)
  loop {
    if code then {
      if taken != document.taken then {
        taken = document.taken
        controls.reopen ()
      }
      if controls.ask () then try send want true
    }
    if !sleeping && !check then if let seen = document.seen then {
      try send ask seen
      sleeping = true
    }
    if ui.due () then {
      ui.frame (ref w) { screen () }
      if quit then return
      if write then {
        status = document.save (ref s)
        write = false
        check = status == fs.Conflict
        ui.again ()
      }
    } else if check && !ui.inflight then {
      status = document.refresh (ref s)
      part = changed ()
      check = false
      if status != fs.Ok || !document.changed || document.dirty () then ui.again ()
    } else if !ui.inflight && status == fs.Ok && document.changed && !document.dirty () then select {
      recv w.inbox m => ui.handle (try m)
      default => document.accept ()
    } else if closing && !ui.inflight && !document.dirty () then return else select {
      recv w.inbox m => ui.handle (try m)
      recv updates update => {
        sleeping = false
        let wake = try update
        if wake == fs.Ok then check = true else {
          document.seen = None
          status = wake
          ui.again ()
        }
      }
      recv finished answered => {
        let _ = try answered
        controls.take ()
        ui.again ()
      }
      recv poked _ => {
        rewrite.advance ()
        ui.again ()
      }
      recv q.asks what => asked (try what) (clone poke)
    }
  }
}

fn asked what Ask, poke wchan bool = {
  var ask = what
  if let models = ask.models then rewrite.given models poke
  if ask.close then closing = true else if !std.fs.same ask.begin.revision (std.fs.any ()) then {
    status = document.take (ref ask.begin)
    part = changed ()
  }
  std.ui.again ()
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
    fs.Conflict => "People saved this file apart. Its page in Home shows every version."
    fs.Invalid => "Expected UTF-8 text with LF line endings."
    fs.Full => "Out of space, or the file is over 4 MiB."
    fs.Offline => "Disconnected. Reopen to verify the saved version."
    fs.Ok => ""
    _ => "File unavailable. Check again before saving."
  }
}

-- The window has no desktop clipboard grant. Keep copy, cut and paste
-- private to this editor, including across a reload.
global clipboard document.Kept

fn clip op int, bytes str, f ref std.ui.Field, t view byte -> bool = {
  use std.ui
  if op == ui.edit.PASTE then {
    let e = ref ui.edit.ed
    if clipboard.len == 0 || !ui.edit.takes (ui.min e.head e.anchor) (ui.max e.head e.anchor) (document.of (ref clipboard)) then return false
    return ui.paste f t (document.of (ref clipboard))
  }
  document.put (ref clipboard) bytes
  true
}

-- The field cannot get more room during a frame. So it gets enough before one
-- for every key that a frame can have, each of them a paste.
const TYPING int = 65536

-- Whether this frame both copies and pastes, so that what it pastes is not
-- known yet.
fn recopied -> bool = {
  var copies = false
  var pastes = false
  for i in 0..std.ui.keyn {
    let key = std.ui.keyevents[i]
    if key.modifiers == std.scene.MOD_META then {
      if key.logical == std.ui.edit.KEY_C || key.logical == std.ui.edit.KEY_X then copies = true
      if key.logical == std.ui.edit.KEY_V then pastes = true
    }
  }
  copies && pastes
}

fn edit = {
  use std.ui
  if focus then {
    ui.grab ()
    focus = false
  }
  document.room (if recopied () then document.LIMIT else document.field.len + TYPING + ui.KEYS * clipboard.len)
  let _ = ui.latin.field 1 (ref document.field) document.text { w = ui.FILL, h = ui.FILL, pad = 14, color = PAPER, radius = 6 } INK "Empty file" DIM (ui.latin.medium ()) { op _ bytes =>
    clip op bytes (ref document.field) document.text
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
    use std.fs
    ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
      ui.box { w = ui.FILL } { ui.cut name INK ui.Start }
      if status != fs.Ok && button 2 "Check" false then check = true
      if !closing && button 8 "Close" false then {
        closing = true
        ui.again ()
      }
      if document.dirty () && !document.changed && button 3 "Save" true then write = true
    }
    if document.loaded then {
      let before = document.dirty ()
      if code then {
        controls.controls ()
        controls.code ()
      } else edit ()
      rewrite.panel ()
      if shortcut && document.dirty () && !document.changed then write = true
      if before != document.dirty () then ui.again ()
    }
    if status != fs.Ok then ui.para (message ()) INK
    if document.changed && status == fs.Ok then compare ()
    if closing && document.dirty () then {
      ui.para "Discard unsaved changes?" INK
      ui.box { row = true, gap = 8 } {
        if button 6 "Cancel" true then {
          closing = false
          ui.again ()
        }
        if button 7 "Discard" false then quit = true
      }
    } else if document.loaded then ui.box { row = true, w = ui.FILL, minh = (if rewrite.on () then 28 else 0), across = ui.Center } {
      ui.box { w = ui.FILL } {
        ui.text (if document.field.len == document.LIMIT then "4 MiB limit reached" else if document.joined then "Not saved yet. Saving replaces the versions that Home showed." else if document.dirty () then "Unsaved changes" else if status == fs.Ok && !document.changed then "Saved" else "Last read version") DIM
      }
      if (!code || controls.source) && rewrite.offered () then {
        if rewrite.long () then ui.text "Select 4096 bytes or less to rewrite" DIM else if button 18 "Rewrite..." false then rewrite.open ()
      }
    }
  }
}

-- Even a page made entirely of empty lines must leave room for the
-- actions. Split at UTF-8 boundaries and reset scrolling on each page.
const PAGE int = 512

fn edge n int -> int = {
  var end = std.ui.min (n * PAGE) document.incoming.len
  while end < document.incoming.len && document.incoming.bytes[end] & 192 == 128 { end = end - 1 }
  end
}

-- The page where the text on offer first differs from the draft.
fn changed -> int = {
  let first = document.apart ()
  var page = std.ui.max 0 (std.ui.min first (document.incoming.len - 1)) / PAGE
  if edge (page + 1) <= first && edge (page + 1) < document.incoming.len then page = page + 1
  page
}

-- A click queued during Check belongs to the version on screen.
fn compare = {
  use std.ui
  let start = edge part
  let end = edge (part + 1)
  ui.key (100 + document.offer)
  ui.box { w = ui.FILL, gap = 8 } {
    ui.box { row = true, gap = 8, across = ui.Center } {
      ui.text (if document.joins then "The version you chose in Home" else "Newer file") INK
      if start > 0 && button 9 "Previous" false then {
        part = part - 1
        ui.again ()
      }
      if end < document.incoming.len && button 10 "Next" false then {
        part = part + 1
        ui.again ()
      }
    }
    ui.key (20 + start)
    ui.box { w = ui.FILL, maxh = ui.max 32 (ui.winh / 4), scroll = true, pad = 10, color = PAPER } {
      if end == 0 then ui.text "Empty file" DIM else ui.para document.incoming.bytes[start..end] INK
    }
    ui.box { row = true, gap = 8 } {
      if button 4 "Discard draft" false then document.accept ()
      if button 5 "Keep draft" false then {
        document.keep ()
        ui.again ()
      }
    }
  }
}
