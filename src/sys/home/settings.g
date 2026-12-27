-- The clock's offset is a document (sys.home.clock). The demo interfaces
-- are shared across browser windows for this session.
global tick opt MonoTime

-- Only schedule a minute boundary while a clock is on screen.
fn now compact bool -> buffer 64 byte = {
  let ns = walltime ()
  tick = Some (monotime () + 1minute - ns % int 1minute * 1ns)
  words (ns / int 1minute + clock.offset) compact
}

fn hours minutes int -> buffer 64 byte = {
  var s = buffer 64 byte
  let h = minutes / 60
  push s (digit (h / 10))
  push s (digit (h % 10))
  push s 58
  push s (digit (minutes / 10 % 6))
  push s (digit (minutes % 10))
  s
}

-- UTC minutes plus the chosen display offset. Count March-based years
-- in a Gregorian 400-year cycle so leap days always end a year.
fn words minutes int, compact bool -> buffer 64 byte = {
  let minuteofday = (minutes % 1440 + 1440) % 1440
  let time = hours minuteofday
  if compact then return time
  let days = (minutes - minuteofday) / 1440
  let d = (days + 719468) % 146097
  let year = (d - d / 1460 + d / 36524 - d / 146096) / 365
  let day = d - (365 * year + year / 4 - year / 100)
  let month = (5 * day + 2) / 153
  let dow = (days % 7 + 7) % 7 * 3
  let m = month * 3
  var s = look.words "ThuFriSatSunMonTueWed"[dow..dow + 3]
  data.add (ref s) " "
  data.add (ref s) "MarAprMayJunJulAugSepOctNovDecJanFeb"[m..m + 3]
  data.add (ref s) (look.num " " (day - (153 * month + 2) / 5 + 1))
  data.add (ref s) ", "
  data.add (ref s) time
  s
}

fn view pane ref files.Browser, id int, w int = {
  use std.ui
  if id == files.SETTINGS then {
    files.heading "Browser"
    if files.button 42 (if pane.hidden then "Show Sidebar" else "Hide Sidebar") ui.icons.Table2d false then {
      pane.hidden = !pane.hidden
      ui.again ()
    }
    files.rule ()
    ui.box { w = ui.FILL } {
      files.link pane files.NETWORK "Demo interfaces" ""
      files.link pane files.STORAGE "Personal" ""
      files.link pane files.DATE_TIME "Clock and UTC offset" ""
      files.link pane files.APPEARANCE "Colors and themes" ""
      files.link pane files.ACCOUNT (if sign_in.name.len > 0 then sign_in.title () else "Signed out") ""
    }
  } else if id == files.NETWORK then network () else if id == files.STORAGE then {
    look.kv "Volume" "Personal" 120 look.colors.quiet
    look.kv "Device" "This computer" 120 look.colors.quiet
    look.kv "Drawings" (devices.summary ()) 120 look.colors.quiet
    if files.listed then look.kv "Desktop aliases" (look.num "" (files.rows.len - files.split ())) 120 look.colors.quiet
    files.link pane files.DEVICES "Offline drawings" ""
    if !files.busy && files.button 43 "Refresh Files" ui.icons.Reload false then files.ask pane files.Browse
  } else if id == files.DATE_TIME then {
    let narrow = w < 240
    if narrow then ui.text (now false) look.colors.text else look.kv "Clock" (now false) 100 look.colors.quiet
    look.kv "Display offset" (zone clock.offset) 100 look.colors.quiet
    ui.key (100 + clock.link.others)
    ui.box { w = ui.FILL, gap = 12 } {
      date pane narrow
      launch.refusal pane.window
    }
  } else if id == files.APPEARANCE then appearance.page.view pane w else if id == files.ACCOUNT then {
    look.kv "Garden" (if sign_in.name.len > 0 then sign_in.title () else "Signed out") 100 look.colors.quiet
    if data.live && files.button 1 (if sign_in.name.len > 0 then "Manage Account" else sign_in.label ()) ui.icons.Person false then sign_in.show ()
  }
}

fn zone minutes int -> buffer 64 byte = {
  var s = look.words (if minutes < 0 then "UTC-" else "UTC+")
  data.add (ref s) (hours (if minutes < 0 then -minutes else minutes))
  s
}

fn joined a str, b str -> buffer 64 byte = {
  var s = look.words a
  data.add (ref s) b
  s
}

-- The clock keeps its last valid offset whatever happens to the file.
-- Every failure says what is shown now and offers the way out. The page
-- is keyed by the texts others wrote, so a press begun before one came is
-- lost and never taken for an answer to it.
fn date pane ref files.Browser, narrow bool = {
  use std.ui std.fs
  let drafting = if clock.draft then true else false
  if !document.available (ref clock.link) then {
    if clock.link.busy then return ui.para "Opening the Clock document..." look.colors.quiet
    ui.para (joined "No files are available here. The clock shows " (zone clock.offset)) look.colors.quiet
    if drafting then ui.para "Your offset has not been saved." look.colors.quiet
    return
  }
  let failed = clock.link.failure != fs.Ok && !clock.link.busy
  if clock.link.now.status != fs.Ok then {
    ui.para (if clock.link.now.status == fs.Missing then "The Clock document was removed." else "The Clock document could not be opened.") look.colors.text
    if drafting && failed then ui.para "Your offset has not been saved." look.colors.quiet
    ui.box { row = true, gap = 6 } {
      if clock.link.now.status != fs.Missing && look.button 9 "Try Again" true then document.reread (ref clock.link)
      if !document.unsettled (ref clock.link.now) && look.button 7 (joined "Create New With " (zone (wish ()))) (clock.link.now.status == fs.Missing) then clock.recreate ()
      if drafting && look.button 8 "Discard" false then clock.discard ()
    }
    return
  }
  if clock.problem != clock.Fine then {
    ui.para (refused ()) look.colors.text
    ui.para (if drafting && failed then "Your offset has not been saved. Repair the document, or replace all of it." else "Repair the document, or replace all of it.") look.colors.quiet
    ui.box { row = true, gap = 6 } {
      if clock.problem != clock.Both && look.button 11 "Edit as Text" true then document.edit (ref clock.link) pane.window "Clock"
      if look.button 10 (joined "Replace With " (zone (wish ()))) (clock.problem == clock.Both) then clock.replace ()
      if drafting && look.button 8 "Discard" false then clock.discard ()
    }
    return
  }
  if let value = clock.draft then if failed then {
    ui.para (unsaved ()) look.colors.text
    ui.box { row = true, gap = 6 } {
      if look.button 6 (joined "Save " (zone value)) true then clock.save ()
      if look.button 8 "Discard" false then clock.discard ()
    }
    return
  }
  ui.box { row = !narrow, gap = 6 } {
    ui.box { row = true, gap = 6 } {
      if look.button 1 "-1 h" false then clock.change (-60)
      if look.button 2 "-15 m" false then clock.change (-15)
      if look.button 3 "UTC" false then clock.utc ()
    }
    ui.box { row = true, gap = 6 } {
      if look.button 4 "+15 m" false then clock.change 15
      if look.button 5 "+1 h" false then clock.change 60
    }
  }
  ui.para (if drafting then "Saving..." else if clock.link.busy then "Reading your Clock document..." else if clock.link.now.file.file == 0 then "Changing the offset creates a Clock document in your files." else "Saved in your Clock document.") look.colors.quiet
  if clock.link.now.file.file != 0 && look.button 11 "Edit as Text" false then document.edit (ref clock.link) pane.window "Clock"
}

-- What a new or replaced document would say.
fn wish -> int = if let value = clock.draft then value else clock.offset

fn unsaved -> str = {
  match clock.link.failure {
    std.fs.Conflict => "The document changed first. Your offset has not been saved."
    std.fs.Full => "Out of room, or too many files are open. Your offset has not been saved."
    _ => "Your offset has not been saved."
  }
}

fn refused -> buffer 64 byte = {
  if clock.problem == clock.Absent then return look.words "The document has no offset_minutes."
  if clock.problem == clock.Both then return look.words "The document has two versions from different computers."
  if clock.problem == clock.Text then return look.words "The document is not a short text file."
  var s = look.num "Line " clock.line
  data.add (ref s) (match clock.problem {
    clock.Unknown => " is not offset_minutes = a number."
    clock.Range => " must be from -720 to 840."
    clock.Repeated => " repeats offset_minutes."
    _ => " needs a whole number of minutes."
  })
  s
}

-- Home has no grant to inspect or administer the host's interfaces.
global disabled u32 = 2

fn network = {
  use std.ui
  ui.para "Demo interfaces. Changes only affect this preview." look.colors.quiet
  for i in 0..3 {
    files.rule ()
    let bit = u32 1 << u32 i
    let on = disabled & bit == 0
    ui.box { row = true, w = ui.FILL, across = ui.Center } {
      files.heading (if i == 0 then "Ethernet 1" else if i == 1 then "Ethernet 2" else "Wi-Fi")
      ui.rect { w = ui.FILL }
      let hit = ui.press (20 + i) { row = true, w = 36, h = 24, padx = 3, along = (if on then ui.End else ui.Start), across = ui.Center, radius = 12, color = (if on then look.colors.accent else look.colors.button) } {
        ui.rect { w = 18, h = 18, radius = 9, color = (if on then look.colors.accenttext else look.colors.window), shadow = 0.5, shadowcolor = look.SHADOW }
      }
      if hit.clicked then {
        disabled = disabled ^ bit
        ui.again ()
      }
    }
    ui.box { w = ui.FILL, gap = 2 } {
      look.kv "MAC address" (if i == 0 then "02:00:00:00:00:01" else if i == 1 then "02:00:00:00:00:02" else "02:00:00:00:00:03") 100 look.colors.quiet
      if on then {
        look.kv "IP address" (if i == 0 then "192.0.2.10" else if i == 1 then "192.0.2.11" else "192.0.2.12") 100 look.colors.quiet
        look.kv "Subnet mask" "255.255.255.0" 100 look.colors.quiet
        look.kv "Router" "192.0.2.1" 100 look.colors.quiet
      }
    }
  }
}
