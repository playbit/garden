-- The Appearance page: a choice of looks, a preview and the seven colors.
-- Only the preview is drawn in colors that are being tried. The actions
-- are keyed by the texts others wrote, as the clock's are.

-- What one window is entering: the color being changed with its digits as
-- text, and the name a copy is about to get, whose field takes the keys
-- once. Spelled is the color the digits were last set to, over a bit that
-- says there is one. Wrong says why an entry or a paste changed nothing.
type Form = rec
  selected int,
  field std.ui.Field,
  digits arr 8 byte,
  spelled u32,
  wrong buffer 128 byte,
  naming bool,
  grabs bool,
  namefield std.ui.Field,
  nametext arr 40 byte

global forms arr files.BROWSERS Form

fn view pane ref files.Browser, w int = {
  use std.ui
  shown = true
  let f = ref forms[frame.FILES - pane.window]
  let t = ref sheets[THEME]
  if subject == Theme && t.link.now.file.file == 0 && t.changed == 0 && !t.link.busy && document.available (ref t.link) then subject = Desktop
  let wide = w >= 480
  ui.box { row = wide, w = ui.FILL, gap = 16 } {
    ui.box { w = (if wide then 180 else ui.FILL), gap = 2 } { choices f }
    preview (viewed ())
  }
  if f.naming then return named f
  let p = viewed ()
  ui.key (200 + (sheet ()).link.others)
  ui.box { w = ui.FILL, gap = 10 } {
    state pane f p
    launch.refusal pane.window
  }
  files.rule ()
  ui.box { row = wide, w = ui.FILL, gap = 16 } {
    ui.box { w = (if wide then 226 else ui.FILL), gap = 2 } { colors f p }
    if subject != Builtin then ui.box { gap = 10 } { picker f (color p f.selected) }
  }
}

-- ---- The choice ----

-- One that was removed, never made or left out of the list.
fn choices f ref Form = {
  use std.ui.icons std.ui std.fs
  let t = ref sheets[THEME]
  let now = ref t.link.now
  if choice 1 "This desktop" icons.Display (subject == Desktop) then pick f Desktop
  if choice 2 "Built-in" icons.Garden (subject == Builtin) then pick f Builtin
  var listed = false
  for i in 0..now.shelf.len {
    let file = now.shelf[i].file
    let here = now.file.file == file
    if here then listed = true
    if choice (10 + i) now.shelf[i].name icons.File (subject == Theme && here) then {
      open file now.shelf[i].name
      f.naming = false
      trim f.wrong
    }
  }
  if !listed && (subject == Theme || t.changed != 0) && choice 30 (theme_name ()) icons.File (subject == Theme) then pick f Theme
  if now.more then ui.para "More are in the Appearances folder." look.colors.quiet
  if !t.link.busy && now.shelf.len == 0 && now.status != fs.Ok && now.status != fs.Missing then ui.para (if now.status == fs.Full then "Too many files are open to list the themes. Close a file." else "The themes could not be listed.") look.colors.text
}

fn choice k int, s str, icon std.ui.icons.Icon, chosen bool -> bool = {
  use std.ui
  let p = ui.press k { row = true, w = ui.FILL, h = 26, padx = 8, gap = 8, across = ui.Center, radius = 4, color = (if chosen then look.colors.selected else 0), hover = (if chosen then look.colors.selected else look.colors.hover) } {
    look.icon icon look.colors.text
    ui.cut s look.colors.text ui.Start
  }
  p.clicked
}

fn pick f ref Form, subject Subject = {
  appearance.subject = subject
  f.naming = false
  trim f.wrong
  std.ui.again ()
}

fn title -> buffer 64 byte = {
  if subject == Desktop then return look.words "Appearance"
  if subject == Builtin then return look.words "Built-in"
  theme_name ()
}

fn theme_name -> buffer 64 byte = {
  let now = ref sheets[THEME].link.now
  for i in 0..now.shelf.len {
    if now.shelf[i].file == now.file.file then return look.words now.shelf[i].name
  }
  look.words (if name.len > 0 then name else "Theme")
}

-- ---- The preview ----

fn preview p look.Palette = {
  use std.ui
  let edge = look.colors.outline
  let kept = look.colors
  look.colors = look.derive p
  let c = ref look.colors
  ui.box { row = true, w = ui.FILL, h = 176, radius = 6, clip = true, border = 1, bordercolor = edge } {
    ui.box { w = ui.FILL, h = ui.FILL, padx = 10, pady = 8, gap = 6, color = c.desktop } {
      ui.cuttitle "Window title" c.title ui.Start
      ui.box { w = ui.FILL, h = ui.FILL, color = c.window, clip = true } {
        ui.box { w = ui.FILL, h = 22, padx = 8, along = ui.Center, color = c.chrome } {
          ui.label "Toolbar" c.quiet 11 false
        }
        ui.rect { w = ui.FILL, h = 1, color = c.chromerule }
        ui.box { w = ui.FILL, pad = 8, gap = 6 } {
          ui.box { row = true, w = ui.FILL, h = 22, padx = 8, gap = 6, across = ui.Center, radius = 4, color = c.accent } {
            look.icon ui.icons.File c.accenttext
            ui.cut "Selected" c.accenttext ui.Start
          }
          ui.cut "Text" c.text ui.Start
          ui.cut "Details" c.quiet ui.Start
          ui.box { row = true, h = 20, padx = 8, across = ui.Center, radius = 5, color = c.button } {
            ui.label "Button" c.text 11 false
          }
        }
      }
    }
    ui.box { w = ui.FILL, h = ui.FILL, pad = 10, gap = 8, color = c.sky } {
      ui.cut "Skyview" c.skytext ui.Start
      ui.box { row = true, w = ui.FILL, h = 64, gap = 8 } {
        ui.box { w = ui.FILL, h = ui.FILL, color = c.window, border = 2, bordercolor = c.highlight } { }
        ui.box { w = ui.FILL, h = ui.FILL, color = c.window } { }
      }
      ui.box { w = ui.FILL, h = 28, radius = 4, color = c.skyfill } { }
      ui.box { row = true, h = 22, padx = 8, across = ui.Center, radius = 4, color = c.clock } {
        ui.label "Clock" c.text 11 false
      }
    }
  }
  look.colors = kept
}

-- ---- What can be done with it ----

fn state pane ref files.Browser, f ref Form, p look.Palette = {
  use std.ui std.fs
  if subject == Builtin then {
    ui.box { row = true, gap = 6 } {
      use_button p true
      copy_button f
      send_button ()
    }
    return about p
  }
  let s = sheet ()
  let link = ref s.link
  let theme = subject == Theme
  if link.busy then return ui.para (if link.saving then "Saving..." else "Reading the document...") look.colors.quiet
  if !document.available link then {
    ui.para "No files are available here, so colors cannot be saved." look.colors.quiet
    if s.changed != 0 && look.button 62 "Discard" false then discard ()
    return
  }
  if link.now.status != fs.Ok then {
    ui.para (if link.now.status == fs.Missing then "The document was removed. The colors shown can go in a new one." else "The document could not be opened.") look.colors.text
    ui.box { row = true, gap = 6 } {
      if link.now.status != fs.Missing && look.button 60 "Try Again" true then document.reread link
      if theme then copy_button f else if !document.unsettled (ref link.now) && legible p && look.button 61 "Create New" (link.now.status == fs.Missing) then renew document.Create
      if s.changed != 0 && look.button 62 "Discard" false then discard ()
    }
    if !theme && !legible p then about p
    return
  }
  if s.problem != Fine then {
    ui.para (refused s.problem s.line) look.colors.text
    ui.para "Repair the document, or replace all of it with the colors shown here." look.colors.quiet
    return ui.box { row = true, gap = 6 } {
      if s.problem != Both && look.button 63 "Edit as Text" true then document.edit link pane.window (title ())
      if (theme || legible p) && look.button 64 "Replace" (s.problem == Both) then renew document.Save
      if s.changed != 0 && look.button 62 "Discard" false then discard ()
    }
  }
  let waiting = s.changed != 0 || loose s
  let usable = theme || legible p
  ui.box { row = true, gap = 6 } {
    if waiting then {
      if usable && look.button 65 "Save" true then save ()
      if s.changed != 0 && look.button 62 "Discard" false then discard ()
    }
    if theme then use_button p (s.changed == 0)
    copy_button f
    if s.changed == 0 && link.now.file.file != 0 && look.button 63 "Edit as Text" false then document.edit link pane.window (title ())
    if s.changed == 0 then send_button ()
  }
  if link.failure != fs.Ok then {
    ui.para (unsaved link.failure) look.colors.text
    if usable then return
  }
  if waiting && usable then return ui.para (if theme then "Save or discard these changes to open another theme." else "These changes have not been saved.") look.colors.quiet
  about p
}

fn about p look.Palette = {
  if !legible p then return std.ui.para (if subject == Desktop && sheets[OURS].changed == 0 then "These are too hard to read, so the desktop keeps its last colors. Text needs more contrast with windows, or window titles with the desktop." else "A desktop cannot use these. Text needs more contrast with windows, or window titles with the desktop.") look.colors.text
  if subject != Desktop && sheets[OURS].changed != 0 then return std.ui.para "This desktop has unsaved changes. Save or discard them to use these colors." look.colors.quiet
  if same p sheets[OURS].palette then std.ui.para "This desktop uses these colors." look.colors.quiet
}

fn use_button p look.Palette, primary bool = {
  let ours = ref sheets[OURS]
  if ours.link.busy || ours.changed != 0 || !document.available (ref ours.link) || !legible p || same p ours.palette && ours.problem == Fine then return
  if look.button 66 "Use on This Desktop" primary then use_shown ()
}

fn copy_button f ref Form = {
  if !copies () then return
  if look.button 67 "Duplicate..." false then {
    var s = title ()
    data.add (ref s) " copy"
    var end = look.min s.len f.nametext.len
    while end > 0 && end < s.len && s[end] & 192 == 128 { end = end - 1 }
    let _ = std.ui.set (ref f.namefield) f.nametext s[0..end]
    f.naming = true
    f.grabs = true
    std.ui.again ()
  }
}

-- The document's text, to send to another person.
fn send_button = {
  if clip.available && look.button 68 "Copy Colors" false then { let _ = clip.publish (whole ()) }
}

fn unsaved failure std.fs.Status -> str = match failure {
  std.fs.Conflict => "The document changed first. Saving again puts your changed colors in it."
  std.fs.Full => "Out of room, or too many files are open. The colors have not been saved."
  std.fs.Occupied => "That name is taken. The colors have not been saved."
  std.fs.Invalid => "That name cannot be used. The colors have not been saved."
  _ => "The colors have not been saved."
}

fn refused problem Problem, line int -> buffer 128 byte = {
  var out = buffer 128 byte
  if problem == Text || problem == Both then {
    data.add128 (ref out) (if problem == Text then "The document is not a short text file." else "The document has two versions from different computers.")
    return out
  }
  data.add128 (ref out) (look.num "Line " line)
  data.add128 (ref out) (match problem {
    Unknown => " does not name one of the seven colors."
    Repeated => " repeats a color."
    _ => " needs a color like #8A9CA9."
  })
  out
}

-- ---- Naming a copy ----

fn named f ref Form = {
  use std.ui
  ui.para "Name the copy" look.colors.text
  if f.grabs then ui.grab ()
  f.grabs = false
  let done = entry 70 (ref f.namefield) f.nametext 260 "Name"
  let s = f.nametext[0..f.namefield.len]
  var fits = s.len > 0
  for c in s { if c == 47 then fits = false }
  ui.box { row = true, gap = 6 } {
    if fits && copies () && (look.button 71 "Create" true || done) then {
      trim name
      for c in s { push name c }
      f.naming = false
      duplicate ()
    }
    if look.button 72 "Cancel" false then {
      f.naming = false
      ui.again ()
    }
  }
  if !fits then ui.para "Use one name without a slash." look.colors.quiet else if !copies () then ui.para (if sheets[THEME].changed != 0 then "Save or discard the open theme's changes first." else "Reading the themes...") look.colors.quiet
}

fn entry k int, f ref std.ui.Field, t view byte, w int, hint str -> bool = {
  use std.ui
  ui.latin.field k f t { w = w, pad = 6, color = look.colors.window, border = 1, bordercolor = look.colors.outline, radius = 3 } look.colors.text hint look.colors.quiet (ui.latin.medium ()) { what gesture text =>
    if what == ui.edit.PASTE then clip.requestpaste gesture
    what != ui.edit.PASTE && clip.publish text
  }
}

-- A single color goes in the field, without the spaces or line ends that
-- came with it. Anything longer is a whole document.
fn pasted f ref Form, text str = {
  std.ui.again ()
  trim f.wrong
  var a = 0
  var b = text.len
  while a < b && text[a] <= 32 { a = a + 1 }
  while b > a && text[b - 1] <= 32 { b = b - 1 }
  if b - a <= f.digits.len then {
    let _ = std.ui.paste (ref f.field) f.digits text[a..b]
    return
  }
  let link = ref (sheet ()).link
  if link.busy || !document.available link then return data.add128 (ref f.wrong) "The colors were not pasted, since the document was busy. Paste again."
  let problem, line = take text
  if problem != Fine then {
    data.add128 (ref f.wrong) "Not pasted. "
    data.add128 (ref f.wrong) (refused problem line)
  }
}

-- The clipboard's text, when one of these fields asked for it.
fn paste text str -> bool = {
  for i in 0..files.BROWSERS {
    let f = ref forms[i]
    if clip.asked (ref f.field) then {
      pasted f text
      return true
    }
    if clip.asked (ref f.namefield) then {
      let _ = std.ui.paste (ref f.namefield) f.nametext text
      return true
    }
  }
  false
}

-- ---- The colors ----

fn label i int -> str = match i {
  0 => "Windows"
  1 => "Text"
  2 => "Accent"
  3 => "Desktop"
  4 => "Window titles"
  5 => "Skyview"
  _ => "Highlight"
}

fn colors f ref Form, p look.Palette = {
  for i in 0..COLORS {
    use std.ui
    let rgb = color p i
    let chosen = i == f.selected && subject != Builtin
    let hit = ui.press (40 + i) { row = true, w = ui.FILL, h = 26, padx = 8, gap = 8, across = ui.Center, radius = 4, color = (if chosen then look.colors.selected else 0), hover = (if chosen then look.colors.selected else look.colors.hover) } {
      ui.rect { w = 16, h = 16, radius = 3, color = look.opaque rgb, border = 1, bordercolor = look.colors.outline }
      ui.cut (label i) look.colors.text ui.Start
      ui.label (hex rgb) look.colors.quiet 11 false
    }
    if hit.clicked then {
      f.selected = i
      trim f.wrong
      ui.again ()
    }
  }
}

-- Twelve hues from light to dark over a row of greys.
-- A whole document can be pasted here.
fn picker f ref Form, now u32 = {
  use std.ui
  for level in 0..7 {
    ui.box { row = true, gap = 2 } {
      for hue in 0..12 {
        let rgb = if level == 6 then u32 0x10101 * u32 (hue * 255 / 11) else shade hue level
        let hit = ui.press (100 + 12 * level + hue) { w = 18, h = 18, radius = 3, color = look.opaque rgb, border = (if rgb == now then 2 else 0), bordercolor = look.colors.text } { }
        if hit.clicked then change f.selected rgb
      }
    }
  }
  if f.spelled != now | 0x1000000 then {
    f.spelled = now | 0x1000000
    trim f.wrong
    let _ = ui.set (ref f.field) f.digits (hex now)
  }
  let done = entry 90 (ref f.field) f.digits 100 "#8A9CA9"
  if clip.wantpaste && clip.asked (ref f.field) then clip.limit = document.LIMIT
  if done then {
    let value = number f.digits[0..f.field.len]
    trim f.wrong
    if value >= 0 then change f.selected (u32 value) else data.add128 (ref f.wrong) "Use six digits, as in #8A9CA9."
    ui.again ()
  }
  if f.wrong.len > 0 then ui.para f.wrong look.colors.text else if clip.available then ui.para "Paste copied colors to try them." look.colors.quiet
}

-- A hue of twelve at three fifths of full saturation.
fn shade hue int, level int -> u32 = {
  let l = match level {
    0 => 0.93
    1 => 0.8
    2 => 0.65
    3 => 0.5
    4 => 0.35
    _ => 0.2
  }
  let a = 0.6 * (if l < 0.5 then l else 1 - l)
  var rgb = u32 0
  for c in 0..3 {
    let k = ((if c == 0 then 0 else if c == 1 then 8 else 4) + hue) % 12
    let t = look.max (-1) (look.min 1 (look.min (k - 3) (9 - k)))
    rgb = rgb << 8 | u32 (int ((l - a * float t) * 255 + 0.5))
  }
  rgb
}
