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
    trim finder.pins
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
      if end > s + 65 && text[s + 64] == 32 && look.ishex text[s..s + 64] then {
        let hash = look.unhex text[s..s + 64]
        if std.ap.equal hash files.source then kept = true else if data.same text[s + 65..end] "sketch.window.main" then {
          if installed.len < 16 then push installed hash
        } else if end - s - 65 <= 128 && finder.pins.len < 64 then {
          var item = finder.Item { hash = hash }
          data.add128 (ref item.name) text[s + 65..end]
          push finder.pins item
        } else problem = true
      }
      s = end + 1
    }
  }
  if sessions then sources.sessions () else {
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

-- Source owns the working tree. A private session alone does not say
-- which of its definitions opened the window, or which pin it came from.
type Origin = rec branch buffer 64 byte, entry buffer 592 byte, pin arr 32 byte

persist origins buffer Origin

fn origin branch str -> int = {
  for i in 0..origins.len { if data.same origins[i].branch branch then return i }
  -1
}

fn record p ref revision.Page = {
  let item = Origin { p.branch, p.entry, p.pin }
  let i = origin p.branch
  if i < 0 then push origins item else origins[i] = item
  commit origins
}

fn copies sketch bool = {
  use std.ui
  load ()
  var shown = 0
  for i in 0..branches.len {
    let j = origin branches[i]
    let window = j >= 0 && !data.same origins[j].entry "sketch.window.main"
    if sketch && window then continue
    shown = shown + 1
    let p = ui.press (920 + i) { row = true, h = 36, w = ui.FILL, padx = 8, gap = 8, across = ui.Center, hover = look.colors.hover, radius = 4 } {
      look.icon ui.icons.Branch look.colors.text
      ui.cut (pretty branches[i]) look.colors.text ui.Start
      ui.label (if window then finder.title origins[j].entry else look.words "Private draft") look.colors.quiet 11 false
      look.icon ui.icons.ChevronRight look.colors.text
    }
    if p.clicked then revision.reopen branches[i]
  }
  if requested then ui.text "Checking private branches..." look.colors.quiet
  if problem then ui.para "Some revisions could not be listed." look.colors.quiet
  if !requested && !problem && shown == 0 then ui.para "Choose Customize in a saved program to start a private branch." look.colors.quiet
  if sketch && look.button 916 "Refresh" false then refresh ()
}

fn installedrow key int, hash arr 32 byte, label str, detail str = {
  use std.ui
  let p = ui.press key { row = true, h = 55, w = ui.FILL, padx = 8, gap = 10, across = ui.Center, radius = 5, hover = look.colors.hover } {
    look.icon ui.icons.Binary look.colors.text
    ui.box { w = ui.FILL, gap = 4 } {
      ui.cuttitle label look.colors.text ui.Start
      ui.cutat (std.base58.encode hash) look.colors.quiet ui.Start (ui.latin.medium ()) (11 * 64)
    }
    ui.label detail look.colors.quiet 11 false
    look.icon ui.icons.ChevronRight look.colors.text
  }
  if p.clicked then revision.show hash 0
}

-- These are source identities. The branch is only a caption, never a
-- lookup for New Drawing. An empty preference follows the launcher.
type Version = rec hash arr 32 byte, branch buffer 64 byte

persist preferred Version
persist tested Version

fn original -> Version = Version { hash = files.source }
fn custom -> bool = !std.ap.equal preferred.hash (arr 32 byte)
fn current -> Version = if custom () then preferred else original ()
fn title item Version -> buffer 64 byte = if item.branch.len > 0 then pretty item.branch else look.words (if std.ap.equal item.hash files.source then "Original" else "Shared Sketch")

fn remember = {
  if trial.branch.len == 0 && known trial.hash then return
  tested = Version { trial.hash, trial.branch }
  commit tested
}

fn known hash arr 32 byte -> bool = std.ap.equal hash files.source || !std.ap.equal hash (arr 32 byte) && (std.ap.equal hash preferred.hash || std.ap.equal hash tested.hash)
fn candidate -> bool = !std.ap.equal tested.hash (arr 32 byte) && !std.ap.equal tested.hash files.source

fn selected pane ref files.Browser -> Version = {
  if std.ap.equal pane.version files.source then return original ()
  if custom () && std.ap.equal pane.version preferred.hash then return preferred
  if candidate () then tested else current ()
}

global confirming bool
global target Version
global checking bool
global failed bool

fn review item Version = {
  if checking || confirming || !files.ready () then return
  target = item
  confirming = true
  failed = false
  std.ui.again ()
}

fn retained result int, text str = {
  checking = false
  if !confirming then return
  failed = result != 0 || !real.starts text "ready locally"
  if !failed then {
    preferred = target
    commit preferred
    confirming = false
  }
  std.ui.again ()
}

fn dialog = {
  use std.ui
  let revert = std.ap.equal target.hash files.source
  for i in 0..ui.keyn {
    if ui.keyevents[i].logical == ui.KEY_ESC then {
      ui.used (i + 1)
      confirming = false
      ui.again ()
      return
    }
  }
  ui.press 699 { overlay = true, w = ui.FILL, h = ui.FILL, across = ui.Center, along = ui.Center, color = look.SHADE } {
    ui.box { w = ui.min 526 ui.winw, radius = 5, clip = true, color = look.colors.chrome, shadow = 24, shadowy = 12, shadowcolor = look.SHADOW, border = 0.5, bordercolor = look.colors.outline } {
      ui.box { w = ui.FILL, h = 24, along = ui.Center, across = ui.Center, color = look.colors.titlebar } {
        ui.title (if revert then "Revert Default" else "Make Default for New Drawings") look.colors.text
      }
      ui.box { w = ui.FILL, pad = 24, gap = 24 } {
        ui.box { w = ui.FILL, row = true, gap = 12, across = ui.Center } {
          look.icon (if revert then ui.icons.Window else ui.icons.PencilLine) look.colors.text
          if revert then files.heading "Use Original for new drawings?" else {
            var question = buffer 128 byte
            data.add128 (ref question) "Use "
            data.add128 (ref question) (title target)
            data.add128 (ref question) " in My Garden?"
            if question.len <= 44 then files.heading question else ui.para question look.colors.text
          }
        }
        ui.para (std.base58.encode target.hash) look.colors.text
        ui.para (if revert then "New drawings will follow the Sketch version that comes with Garden, including future updates. Existing drawings and open views keep their versions." else "Only new Sketch drawings will use this exact program. Existing drawings and open views keep their versions.") look.colors.text
        if failed then ui.para "This version is unavailable. Your default is unchanged. Check its source and try again." look.colors.text
        ui.box { row = true, w = ui.FILL, gap = 8, along = ui.End, across = ui.Center } {
          if checking then ui.text "Checking version..." look.colors.quiet
          if look.button 1 "Cancel" false then {
            confirming = false
            ui.again ()
          } else if !checking && look.button 2 (if revert then "Revert Default" else "Make Default") true then {
            if revert then {
              preferred = Version { }
              commit preferred
              confirming = false
              if files.pending == files.Create && !files.committed && files.status == std.fs.Unavailable then files.status = std.fs.Ok
            } else {
              checking = real.queue real.AskOnDemand 0 "" (fs.shared.hex target.hash) ""
              failed = !checking
            }
            ui.again ()
          }
        }
      }
    }
  }
}

-- A launcher update can ship the pinned revision. It is still a pin.
fn version pane ref files.Browser, key int, item Version = {
  use std.ui std.ap
  let plan = updates.get pane
  let frozen = plan.phase != updates.Closed
  let chosen = ap.equal item.hash (if frozen then plan.target.hash else (selected pane).hash)
  let active = ap.equal item.hash (current ()).hash
  let initial = ap.equal item.hash files.source
  var local = initial && kept
  for hash in installed { if ap.equal hash item.hash then local = true }
  let p = ui.press key { row = true, h = 58, w = ui.FILL, padx = 10, gap = 10, across = ui.Center, radius = 5, color = (if chosen then look.colors.chrome else look.colors.window), hover = (if frozen then 0 else look.colors.hover) } {
    look.icon (if initial then ui.icons.PencilLine else ui.icons.Branch) look.colors.text
    ui.box { w = ui.FILL, gap = 5 } {
      ui.cuttitle (title item) look.colors.text ui.Start
      ui.cutat (std.base58.encode item.hash) look.colors.quiet ui.Start (ui.latin.medium ()) (11 * 64)
    }
    if local then ui.label "Installed" look.colors.quiet 11 false else if chosen && !frozen && !requested && !sharing.receiving () && files.ready () && look.button (key + 40) "Keep Offline" false then sharing.pin item.hash true
    if active then look.icon ui.icons.Checkmark look.colors.text
    if !frozen && (!active || initial && custom ()) && files.ready () && !checking && look.button (key + 10) (if initial then "Revert Default..." else "Set Default...") false then {
      pane.version = item.hash
      review item
    }
  }
  if p.clicked && !frozen then {
    pane.version = item.hash
    ui.again ()
  }
}

fn footer pane ref files.Browser, w int = {
  let item = selected pane
  std.ui.rect { w = std.ui.FILL }
  if w >= 350 && look.button 46 "Show Source" false then revision.show item.hash 0
  if std.ap.equal item.hash (current ()).hash then files.newdrawing pane else if !checking && look.button 59 (if std.ap.equal item.hash files.source then "Revert Default..." else "Make Default for New Drawings...") true then review item
}

fn saved hash arr 32 byte = {
  var label = look.words "Saved   "
  if std.ap.equal hash files.source then data.add (ref label) "Original" else if std.ap.equal hash preferred.hash then data.add (ref label) (title preferred) else if std.ap.equal hash tested.hash then data.add (ref label) (title tested) else data.add (ref label) "Sketch"
  data.add (ref label) "   ·   "
  data.add (ref label) (look.short (std.base58.encode hash))
  files.caption label look.colors.quiet
}

fn versions pane ref files.Browser, reviewing bool = {
  use std.ui
  ui.box { w = ui.FILL, padx = 16, pady = 16, gap = 8 } {
    use std.ap
    ui.box { row = true, w = ui.FILL, h = 28, across = ui.Center, gap = 8 } {
      ui.title "New drawings" look.colors.text
      ui.cutat (title (current ())) look.colors.quiet ui.End (ui.latin.medium ()) (11 * 64)
      ui.label "·   Your default" look.colors.quiet 11 false
    }
    version pane 901 (original ())
    if custom () && !ap.equal preferred.hash files.source && !ap.equal preferred.hash tested.hash then version pane 902 preferred
    if candidate () then version pane 903 tested
    if !reviewing then {
      for i in 0..installed.len {
        let hash = installed[i]
        if !ap.equal hash preferred.hash && !ap.equal hash tested.hash then installedrow (1000 + i) hash "Sketch" "Installed"
      }
      if !candidate () && !custom () then ui.para "Try a private Sketch revision to make it available here." look.colors.quiet
    }
  }
}

fn sketch pane ref files.Browser = {
  use std.ui std.ap
  load ()
  versions pane false
  files.rule ()
  ui.box { w = ui.FILL, padx = 16, pady = 16, gap = 8 } {
    let n = files.split ()
    ui.box { w = ui.FILL, row = true, across = ui.Center } {
      ui.title "Existing drawings" look.colors.text
      ui.rect { w = ui.FILL }
      if files.ready () && n > 0 && pane.editing == files.Browse then {
        if look.button 954 "Review Existing Drawings..." false then updates.begin pane (selected pane) 0
      }
    }
    if files.opening then ui.text (devices.summary ()) look.colors.quiet else if n == 0 then ui.text "No drawings yet" look.colors.quiet else {
      ui.list 904 { w = ui.FILL, h = ui.min 328 (n * 82) } n 82 { i =>
        let row = ref files.rows[i]
        let j = files.attached (files.personal row.id)
        let p = ui.press (700 + i) { row = true, h = 78, w = ui.FILL, padx = 8, gap = 12, across = ui.Center, radius = 5, hover = look.colors.hover } {
          pictures.show row.id row.revision 64
          ui.box { w = ui.FILL, gap = 6 } {
            files.filename i look.colors.text
            if row.conflict || ap.equal row.program (arr 32 byte) then files.caption (devices.label i) look.colors.quiet else saved row.program
            var note = look.words (files.info row.id)
            if j >= 0 then {
              data.add (ref note) "   ·   "
              data.add (ref note) (look.short (std.base58.encode files.sheets[j].entry))
            }
            files.caption note look.colors.quiet
          }
          if j < 0 && !row.conflict && known row.program && !ap.equal row.program files.source && files.ready () && pane.editing == files.Browse then {
            if look.button (1300 + i) "Revert..." false then updates.begin pane (original ()) row.id
          } else look.icon ui.icons.ChevronRight look.colors.text
        }
        if p.clicked then files.reveal pane row.id
      }
    }
  }
  files.rule ()
  ui.box { w = ui.FILL, pad = 16, gap = 10 } {
    let item = selected pane
    var caption = look.words "Share "
    if item.branch.len == 0 && !ap.equal item.hash files.source then data.add (ref caption) "this version" else data.add (ref caption) (title item)
    ui.box { w = ui.FILL, row = true, across = ui.Center, gap = 8 } {
      ui.cuttitle caption look.colors.text ui.Start
      ui.label "Program only" look.colors.quiet 11 false
    }
    ui.box { w = ui.FILL, row = true, gap = 8, across = ui.Center } {
      ui.cutat (std.base58.encode item.hash) look.colors.text ui.Start (ui.latin.medium ()) (11 * 64)
      if !sharing.receiving () && look.button 955 "Share Program..." false then sharing.offer item
    }
    ui.para "Recipients get the code and its dependencies. No drawing, guest list, private grant or Agent conversation is included." look.colors.quiet
  }
  files.rule ()
  ui.box { w = ui.FILL, pad = 16, gap = 10 } {
    ui.title "My private branches" look.colors.text
    copies true
  }
}
