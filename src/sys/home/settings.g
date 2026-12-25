-- Settings belong to the current browser visit. The clock offset and
-- demo interfaces are shared across browser windows for this session.
global offset int

global tick opt MonoTime

-- Only schedule a minute boundary while a clock is on screen.
fn now compact bool -> buffer 64 byte = {
  let ns = walltime ()
  tick = Some (monotime () + 1minute - ns % int 1minute * 1ns)
  clock (ns / int 1minute + offset) compact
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
fn clock minutes int, compact bool -> buffer 64 byte = {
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
    var zone = look.words (if offset < 0 then "UTC-" else "UTC+")
    data.add (ref zone) (hours (if offset < 0 then -offset else offset))
    look.kv "Display offset" zone 100 look.colors.quiet
    ui.box { row = !narrow, gap = 6 } {
      ui.box { row = true, gap = 6 } {
        if look.button 1 "-1 h" false then adjust (-60)
        if look.button 2 "-15 m" false then adjust (-15)
        if look.button 3 "UTC" false then adjust (-offset)
      }
      ui.box { row = true, gap = 6 } {
        if look.button 4 "+15 m" false then adjust 15
        if look.button 5 "+1 h" false then adjust 60
      }
    }
    ui.para "This offset applies to the Skyview clock for this session." look.colors.quiet
  } else if id == files.ACCOUNT then {
    look.kv "Garden" (if sign_in.name.len > 0 then sign_in.title () else "Signed out") 100 look.colors.quiet
    if data.live && files.button 1 (if sign_in.name.len > 0 then "Manage Account" else sign_in.label ()) ui.icons.Person false then sign_in.show ()
  }
}

fn adjust minutes int = {
  offset = std.ui.max (-720) (std.ui.min 840 (offset + minutes))
  std.ui.again ()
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
