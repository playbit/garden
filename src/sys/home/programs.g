-- Installed pins and editable sessions have different lifetimes. Neither
-- changes the default chosen by the launcher or a drawing's saved entry.
global installed buffer 16 arr 32 byte

global kept bool
global branches buffer 16 buffer 64 byte
global listed bool
global requested bool
global problem bool

fn refresh = {
  listed = false
  std.ui.again ()
}

fn load = {
  if listed || requested then return
  if !real.offer real.AskPrograms 0 "" "" "" then return
  requested = true
  listed = true
  problem = false
}

fn answer result int, text str, sessions bool = {
  requested = false
  if sessions then trim branches else {
    trim installed
    kept = false
  }
  if result != 0 || real.cut then problem = true else if sessions then {
    var s = 0
    while s < text.len {
      let end = real.lineend text s
      let line = text[s..end]
      let a = real.wordend line 0
      let b = real.wordend line (look.min line.len (a + 1))
      if a > 13 && b > a + 1 && real.starts line "edit-private-" && data.same line[5..a] line[a + 1..b] && branches.len < 16 then push branches (look.words line[5..a])
      s = end + 1
    }
  } else {
    var s = 0
    while s < text.len {
      let end = real.lineend text s
      if end > s + 65 && look.ishex text[s..s + 64] then {
        let hash = look.unhex text[s..s + 64]
        if std.ap.equal hash files.source then kept = true else if data.same text[s + 65..end] "sketch.window.main" && installed.len < 16 then push installed hash
      }
      s = end + 1
    }
  }
  if !sessions then {
    requested = real.queue real.AskBranches 0 "" "" ""
    if !requested then problem = true
  }
}

fn pretty branch str -> buffer 64 byte = {
  var name = buffer 64 byte
  for i in 8..branch.len {
    let c = branch[i]
    push name (if c == 45 then 32 else if i == 8 && c >= 97 && c <= 122 then c - 32 else c)
  }
  name
}

fn copies = {
  use std.ui
  load ()
  for i in 0..branches.len {
    let p = ui.press (920 + i) { row = true, h = 36, w = ui.FILL, padx = 8, gap = 8, across = ui.Center, hover = look.HOVER, radius = 4 } {
      ui.icon ui.icons.Branch false
      ui.cut (pretty branches[i]) look.BLACK ui.Start
      ui.label "Private draft" look.GREY 11 false
      ui.icon ui.icons.ChevronRight false
    }
    if p.clicked then revision.reopen branches[i]
  }
  if requested then ui.text "Checking private branches..." look.GREY
  if problem then ui.para "Some revisions could not be listed." look.GREY
  if !requested && !problem && branches.len == 0 then ui.para "Choose Customize in a saved program to start a private branch." look.GREY
  if look.button 916 "Refresh" false then refresh ()
}

fn version key int, hash arr 32 byte, label str, detail str = {
  use std.ui
  let p = ui.press key { row = true, h = 55, w = ui.FILL, padx = 8, gap = 10, across = ui.Center, radius = 5, hover = look.HOVER } {
    ui.icon ui.icons.Binary false
    ui.box { w = ui.FILL, gap = 4 } {
      ui.cuttitle label look.BLACK ui.Start
      ui.cutat (std.base58.encode hash) look.GREY ui.Start (ui.latin.medium ()) (11 * 64)
    }
    ui.label detail look.GREY 11 false
    ui.icon ui.icons.ChevronRight false
  }
  if p.clicked then revision.show hash 0
}

fn sketch pane ref files.Browser = {
  use std.ui
  load ()
  ui.box { w = ui.FILL, padx = 16, pady = 16, gap = 8 } {
    ui.title "New drawings" look.BLACK
    version 901 files.source "Sketch" (if kept then "Default  ·  Installed" else "Default")
    for i in 0..installed.len { version (1000 + i) installed[i] "Sketch" "Installed" }
  }
  files.rule ()
  ui.box { w = ui.FILL, padx = 16, pady = 16, gap = 8 } {
    ui.title "Existing drawings" look.BLACK
    ui.para "Each drawing keeps its saved program. An open view can still be using an earlier revision." look.GREY
    let n = files.split ()
    if files.opening then ui.text (devices.summary ()) look.GREY else if n == 0 then ui.text "No drawings yet" look.GREY else ui.list 904 { w = ui.FILL, h = ui.min 384 (n * 64) } n 64 { i =>
      let row = ref files.rows[i]
      let j = files.attached row.id
      let p = ui.press (700 + i) { row = true, h = 56, w = ui.FILL, padx = 8, gap = 10, across = ui.Center, radius = 5, hover = look.HOVER } {
        ui.icon ui.icons.File false
        ui.box { w = ui.FILL, gap = 4 } {
          files.filename i look.BLACK
          if row.conflict || std.ap.equal row.program (arr 32 byte) then files.caption (devices.label i) look.GREY else {
            var note = look.words "Saved   "
            data.add (ref note) (look.short (std.base58.encode row.program))
            if std.ap.equal row.program files.source then data.add (ref note) "   ·   Default"
            files.caption note look.GREY
          }
        }
        if j < 0 then ui.label "Closed" look.GREY 11 false else {
          var live = look.words "Open   "
          data.add (ref live) (look.short (std.base58.encode files.sheets[j].entry))
          ui.label live look.GREY 11 false
        }
        ui.icon ui.icons.ChevronRight false
      }
      if p.clicked then files.reveal pane row.id
    }
  }
  files.rule ()
  ui.box { w = ui.FILL, pad = 16, gap = 10 } {
    ui.title "My private branches" look.BLACK
    copies ()
  }
}
