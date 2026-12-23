-- Skyview's lower left corner stays put when a rail or the map scrolls.
-- Dimensions from Figma 232:207462 are in display units, while the
-- map's live scenes and their input targets share a zoomed coordinate system.
global open bool

global phase f32
global sampled MonoTime
global tick MonoTime
global page int
global offset int
global scrollkey u64

const PAPER u64 = 0x3C003A653AD73B09
const BAND u64 = 0x3C00385138C7390C
const INK u64 = 0x3C0026FF27912791

fn dp units int -> int = int (f32 units / rail.zoom + 0.5)
fn visible -> bool = open || phase > 0
fn animating -> bool = if open then phase < 1 else phase > 0

fn toggle = {
  open = !open
  sampled = monotime ()
  rail.holdkey = 0
  std.ui.again ()
}

fn reset = {
  open = false
  phase = 0
}

fn advance now MonoTime = {
  if !animating () then return
  let step = f32 (now - sampled) / f32 240ms
  phase = std.ui.clampf (phase + (if open then step else -step)) 0 1
  sampled = now
}

fn selectpage step int = {
  page = std.ui.max 0 (std.ui.min 3 (page + step))
  std.ui.again ()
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

fn text s str, size int, color u64 = std.ui.cutat s color std.ui.Start (std.ui.latin.medium ()) (dp (size * 64))

fn item key str, value str = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = dp 25, across = ui.Center } {
    ui.box { w = dp 105 } { text key 13 look.BLACK }
    ui.box { w = ui.FILL } { text value 13 look.BLACK }
  }
}

fn button k int, label str -> bool = {
  let b = std.ui.press k { h = dp 32, padx = dp 12, along = std.ui.Center, color = BAND, pressed = look.PRESS, radius = dp 5 } {
    std.ui.label label look.BLACK (dp 13) false
  }
  b.clicked
}

fn card title str, index int, body (fn) = {
  use std.ui
  ui.box { w = ui.FILL, radius = dp 6, clip = true, border = 1.5 / rail.zoom, bordercolor = BAND } {
    ui.box { row = true, h = dp 40, w = ui.FILL, across = ui.Center, padx = dp 12, color = BAND } {
      ui.box { w = ui.FILL } { text title 16 look.BLACK }
      if index >= 0 then socket index
    }
    ui.box { w = ui.FILL, padx = dp 12, pady = dp 8 } { body () }
  }
}

fn content now int = {
  if page == 0 then network () else if page == 1 then {
    card "Personal" (-1) {
      item "Location" "This computer"
      item "Drawings" (devices.summary ())
      if files.listed then item "Desktop aliases" (look.num "" (files.rows.len - files.split ()))
    }
  } else if page == 2 then {
    card "Date & Time" (-1) {
      item "Clock" (clock now false)
      var zone = look.words (if offset < 0 then "UTC-" else "UTC+")
      data.add (ref zone) (hours (if offset < 0 then -offset else offset))
      item "Display offset" zone
      std.ui.rect { h = dp 8 }
      std.ui.box { row = true, gap = dp 6 } {
        if button 1 "-1 h" then adjust (-60)
        if button 2 "-15 m" then adjust (-15)
        if button 3 "UTC" then adjust (-offset)
        if button 4 "+15 m" then adjust 15
        if button 5 "+1 h" then adjust 60
      }
    }
  } else {
    card "Account" (-1) {
      item "Garden" (if sign_in.name.len > 0 then sign_in.title () else "Signed out")
      if data.live then {
        std.ui.rect { h = dp 8 }
        if button 1 (if sign_in.name.len > 0 then "Manage Account" else sign_in.label ()) then sign_in.show ()
      }
    }
  }
}

fn adjust minutes int = {
  offset = std.ui.max (-720) (std.ui.min 840 (offset + minutes))
  std.ui.again ()
}

fn sidebar = {
  for i in 0..4 {
    use std.ui
    let name = if i == 0 then "Network" else if i == 1 then "Storage" else if i == 2 then "Date & Time" else "Account"
    ui.press (10 + i) { w = ui.FILL, h = dp 32, padx = dp 12, along = ui.Center, color = (if page == i then INK else 0), radius = dp 4 } { _ =>
      if page != i && ui.pressin.owner == ui.els[ui.current].key then {
        page = i
        ui.again ()
      }
      text name 13 (look.ink (page == i))
    }
  }
}

fn view m rail.Map = {
  use std.ui
  let ns = walltime ()
  let now = ns / int 1minute + offset
  tick = monotime () + 1minute - ns % int 1minute * 1ns
  let pad = dp (ui.min 20 (ui.winw / 24))
  let width = ui.min (dp 964) (m.wide - 2 * pad)
  let height = ui.min (dp 558) (m.tall - 2 * pad)
  let small = ui.min width (dp (ui.max 96 (ui.min 219 (ui.winw / 5 - 28))))
  let foot = ui.min (dp 36) height
  let t = phase * phase * (3 - 2 * phase)
  let w = small + int (f32 (width - small) * t)
  let h = foot + int (f32 (height - foot) * t)
  let bottom = m.tall - pad
  if visible () then {
    ui.key 61000
    ui.box { overlay = true } {
      let away = ui.press 1 { w = m.wide, h = m.tall } { }
      if away.clicked && open then toggle ()
    }
  }
  ui.key 61001
  ui.box { overlay = true, offsetx = f32 pad, offsety = f32 (bottom - h), fade = 1 - m.fade } {
    let surface = if t == 0 then 0x35E63C003B2C39E7 else ui.half (0.37 + 0.63 * t) << 48 | PAPER & 0xFFFFFFFFFFFF
    ui.press 1 { w = w, h = h, clip = true, radius = dp 12, color = surface, shadow = 14 * t / rail.zoom, shadowy = 12 * t / rail.zoom, shadowcolor = ui.half (0.25 * t) << 48, border = 0.5 / rail.zoom, bordercolor = (if visible () then look.PRESS else look.WHITE) } { _ =>
      if h > foot then {
        let nav = ui.min (dp 184) (width / 3)
        let inset = dp 8
        ui.box { w = w, h = h - foot, clip = true, fade = 1 - t } {
          ui.box { row = true, w = width, h = height - foot, gap = inset, pad = inset } {
            ui.box { w = nav, h = ui.FILL } { sidebar () }
            ui.key (100 + page)
            ui.box { w = ui.max 1 (ui.min (dp 401) (width - nav - 3 * inset)), h = ui.FILL, gap = dp 8, scroll = true } {
              scrollkey = ui.els[ui.current].key
              content now
            }
          }
        }
      }
      let hit = ui.press 2 { row = true, w = small, h = foot, padx = dp 8, gap = dp 8, across = ui.Center, pressed = look.HOVER } {
        ui.sizedicon ui.icons.Garden false (dp 20)
        ui.box { w = ui.FILL } { text (clock now (small < dp 182)) 16 look.BLACK }
      }
      if hit.clicked then toggle ()
    }
  }
}

-- Home has no grant to inspect or administer the host's interfaces.
-- These switches affect only the three examples in the design.
global disabled u32 = 2

fn socket index int = {
  use std.ui
  let bit = u32 1 << u32 index
  let on = disabled & bit == 0
  let hit = ui.press 9 { row = true, w = dp 36, h = dp 24, padx = dp 2, along = (if on then ui.End else ui.Start), across = ui.Center, radius = dp 12, color = (if on then 0x3C002AF92AF92AF9 else look.HOVER) } {
    ui.rect { w = dp 18, h = dp 18, radius = dp 9, color = look.WHITE, shadow = 0.5 / rail.zoom, shadowcolor = look.PRESS }
  }
  if hit.clicked then {
    disabled = disabled ^ bit
    ui.again ()
  }
}

fn network = {
  for i in 0..3 {
    std.ui.key (20 + i)
    card (if i == 0 then "Ethernet 1" else if i == 1 then "Ethernet 2" else "Wi-Fi") i {
      item "MAC address" (if i == 0 then "02:00:00:00:00:01" else if i == 1 then "02:00:00:00:00:02" else "02:00:00:00:00:03")
      if disabled & u32 1 << u32 i == 0 then {
        item "IP address" (if i == 0 then "192.0.2.10" else if i == 1 then "192.0.2.11" else "192.0.2.12")
        item "Subnet mask" "255.255.255.0"
        item "Router" "192.0.2.1"
      }
    }
  }
  std.ui.label "Demo interfaces · Changes only affect this preview" look.GREY (dp 12) false
}
