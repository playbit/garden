-- Each window is either an immutable program or a local Source session.
-- Keep one request outstanding per window. Its slot, selection and text
-- stay alive until the ordered gateway reply finishes.
const WINDOWS int = 3

type Step = enum#u32 Idle#0 | Entry#1 | Listing#2 | Showing#3 | Creating#4 | Reading#5 | Saving#6 | Testing#7

type Page = rec
  id int,
  pin arr 32 byte,
  file int,
  space int,
  branch buffer 64 byte,
  session buffer 64 byte,
  draft real.Draft,
  step Step,
  entry buffer 592 byte,
  selected buffer 592 byte,
  requested buffer 592 byte,
  folder buffer 592 byte,
  contents buffer 65536 byte,
  offsets buffer 1024 int,
  code arr 65536 byte,
  field std.ui.Field,
  editing bool,
  overview bool,
  first int,
  scrollto int,
  focus bool,
  note buffer 512 byte

global pages arr WINDOWS Page
global warning buffer 128 byte
global naming int
global namefield std.ui.Field
global input arr 40 byte
global grab bool

fn page id int -> ref Page = ref pages[frame.CODE - id]
fn standalone p ref Page -> bool = p.entry.len > 0 && !data.same p.entry "sketch.window.main"

fn title id int -> buffer 64 byte = {
  let p = page id
  if p.branch.len > 0 then return programs.pretty p.branch
  var t = if standalone p then finder.title p.entry else look.words (if p.entry.len > 0 || std.ap.equal p.pin files.source then "Sketch" else "Program")
  data.add (ref t) "   ·   "
  let hash = std.base58.encode p.pin
  data.add (ref t) hash[0..look.min 9 hash.len]
  t
}

fn tell p ref Page, text str = {
  trim p.note
  data.addtext (ref p.note) text
  std.ui.again ()
}

fn ask p ref Page, step Step = {
  if p.step != Idle then return
  tell p ""
  if !real.queue real.AskCode p.id "" "" "" then {
    tell p "Home is busy. Try again."
    return
  }
  p.step = step
}

fn slot -> int = {
  for i in 0..WINDOWS {
    let id = frame.CODE - i
    if frame.index id < 0 && frame.opening != id then return id
  }
  trim warning
  data.add128 (ref warning) "Close a source window to open another."
  std.ui.again ()
  0
}

fn begin id int, hash arr 32 byte, file int, branch str -> ref Page = {
  let p = page id
  p.id = id
  p.pin = hash
  p.file = file
  p.space = 0
  p.branch = look.words branch
  p.session = look.words ""
  if branch.len > 0 then {
    data.add (ref p.session) "edit-"
    data.add (ref p.session) branch
  }
  trim p.contents
  trim p.offsets
  trim p.folder
  trim p.entry
  trim p.selected
  trim p.requested
  p.editing = false
  p.overview = false
  p.first = 0
  p.scrollto = -1
  p.focus = false
  p.field = std.ui.Field { flags = std.ui.FIELD_MULTI }
  p.step = Idle
  frame.open id
  p
}

fn show hash arr 32 byte, file int = inspect hash file 0

-- The branch is only a way back. Every source read still uses the
-- program hash of the running window, even after the next draft save.
fn inspect hash arr 32 byte, file int, space int = {
  for i in 0..WINDOWS {
    let p = ref pages[i]
    if p.id != 0 && frame.index p.id >= 0 && p.branch.len == 0 && std.ap.equal p.pin hash then {
      p.file = file
      p.space = space
      frame.open p.id
      if p.step == Idle then ask p Entry
      return
    }
  }
  let id = slot ()
  if id != 0 then {
    let p = begin id hash file ""
    p.space = space
    ask p Entry
  }
}

fn raise branch str -> bool = {
  for i in 0..WINDOWS {
    let p = ref pages[i]
    if p.id != 0 && frame.index p.id >= 0 && data.same p.branch branch then {
      frame.open p.id
      return true
    }
  }
  false
}

fn reopen branch str = {
  if raise branch then return
  let id = slot ()
  if id == 0 then return
  let p = begin id (arr 32 byte) 0 branch
  let i = programs.origin branch
  if i >= 0 then {
    p.entry = programs.origins[i].entry
    p.pin = programs.origins[i].pin
    if standalone p then p.selected = p.entry
  }
  ask p Reading
}

fn request p ref Page, step Step, path str = {
  if p.step != Idle then return
  if p.editing then {
    tell p "Save or cancel this edit first."
    return
  }
  trim p.requested
  for b in path { push p.requested b }
  ask p step
}

fn sendone g ref std.gateway.Gateway, id int -> bool = {
  use std.gateway
  let p = page id
  let check = sha256 (encode p.draft)
  match p.step {
    Entry => gateway.sourceat g gateway.SourceShow (gateway.SOURCE_BASE | gateway.SOURCE_DEFINITION) "" "" "" "" "" 0 p.pin
    Listing | Showing => {
      let op = if p.step == Listing then gateway.SourceList else gateway.SourceShow
      let flags = if p.step == Listing then u32 0 else gateway.SOURCE_DEFINITION
      if p.branch.len == 0 then return gateway.sourceat g op (gateway.SOURCE_BASE | flags) "" "" p.requested "" "" 0 p.pin
      gateway.sourceat g op (gateway.SOURCE_IF_SESSION | flags) p.session p.branch p.requested "" "" 0 check
    }
    Creating => gateway.sourceat g gateway.SourceOpen gateway.SOURCE_BASE p.session p.branch "" "" "" 0 p.pin
    Reading => gateway.source g gateway.SourceSessions 0 p.session "" "" "" ""
    Testing => gateway.sourceat g gateway.SourceHash gateway.SOURCE_IF_SESSION p.session p.branch (if standalone p then p.entry else "sketch.window.main") "" "" 0 check
    Saving => gateway.sourceat g gateway.SourcePut (gateway.SOURCE_IF_SESSION | gateway.SOURCE_DEFINITION) p.session p.branch p.selected "" p.code[0..p.field.len] 0 check
    Idle => false
  }
}

-- The same LIST format as real.listed. Keep offsets into this window's
-- reply so switching windows cannot change the displayed definitions.
fn answer id int, result int, text str, err str = {
  let p = page id
  let step = p.step
  p.step = Idle
  if result != 0 || real.cut then {
    if step == Creating then {
      trim warning
      programs.refresh ()
      frame.close id
      data.add128 (ref warning) (if err.len > 0 then err else "Could not create that branch.")
      return
    }
    if step == Entry then {
      trim p.entry
      trim p.selected
      trim p.contents
      trim p.offsets
      trim p.folder
      p.field.len = 0
    }
    if result == std.gateway.SOURCE_CHANGED then tell p "This draft changed elsewhere. Copy your edits before reloading." else if real.cut then tell p "This definition or listing is too large to display." else if err.len > 0 then tell p err else tell p "Source could not complete this request."
    return
  }
  if step == Testing then {
    if text.len < 65 || text[64] != 32 || !look.ishex text[0..64] then return tell p "Cannot find the program entry in this draft."
    let hash = look.unhex text[0..64]
    if !standalone p then return trial.choose p hash
    if launch.owner != 0 || sharing.phase != sharing.Closed then return tell p "Finish the current program request first."
    for i in 0..files.VIEWS {
      let app = ref launch.windows[i]
      if app.scene != 0 && data.same app.branch p.branch && std.ap.equal app.hash hash then return frame.open (frame.APP - i)
    }
    finder.prepare id sharing.Window hash
    return
  }
  if step == Creating || step == Saving then {
    if text.len < 65 || !look.ishex text[0..64] || text[64] != 10 then {
      tell p "Source did not return a complete draft revision."
      return
    }
    p.draft.root = look.unhex text[0..64]
    if step == Creating then {
      p.draft.base = arr 32 byte
      programs.record p
      programs.refresh ()
      request p Showing p.selected
    } else {
      p.editing = false
      p.first = 0
      tell p "Draft saved."
      data.touched p.session
    }
    return
  }
  if step == Reading then {
    p.field.len = 0
    trim p.contents
    trim p.offsets
    trim p.folder
    let n = p.branch.len
    if text.len != n + 196 || !data.same text[0..n] p.branch || !look.ishex text[n + 1..n + 65] || !look.ishex text[n + 66..n + 130] || !data.same text[n + 131..n + 195] real.ZERO_HASH then {
      tell p "This draft is unavailable or has an unresolved merge."
      return
    }
    p.draft = real.Draft { look.unhex text[n + 1..n + 65], look.unhex text[n + 66..n + 130] }
    if p.selected.len > 0 then request p Showing p.selected else request p Listing ""
    return
  }
  if step == Listing then {
    p.folder = p.requested
    trim p.contents
    trim p.offsets
    p.scrollto = 0
    for b in text { push p.contents b }
    var s = 0
    while s < text.len {
      let end = real.lineend text s
      let line = text[s..end]
      if real.starts line "namespace " || line.len > 66 && look.ishex line[0..64] then {
        if p.offsets.len == 1024 then {
          tell p "Showing the first 1024 entries."
          break
        }
        if line.len > 66 && !real.starts line "namespace " && data.same p.folder (source.space p.selected) then {
          let a = real.wordend line 65 + 1
          if a < line.len && data.same (source.last p.selected) line[a..real.wordend line a] then p.scrollto = p.offsets.len
        }
        push p.offsets s
      }
      s = end + 1
    }
    return
  }
  p.overview = step == Entry
  p.first = 0
  var start = 0
  if step == Entry then {
    let end = real.lineend text 0
    if end == 0 || end > 584 || end == text.len then {
      tell p "No readable entry in this program."
      return
    }
    trim p.entry
    for b in text[0..end] { push p.entry b }
    p.selected = p.entry
    start = end + 1
  } else p.selected = p.requested
  let _ = std.ui.set (ref p.field) p.code text[start..text.len]
  p.field.anchor = 0
  p.field.caret = 0
  let parent = copy (if p.overview && !standalone p then source.space (source.space p.selected) else source.space p.selected)
  if p.contents.len == 0 || !data.same parent p.folder then request p Listing parent
}

fn canclose id int -> bool = {
  let p = page id
  if p.step != Idle || trial.preparing () && data.same trial.branch p.branch then return false
  if p.editing then {
    tell p "Save or cancel this edit before closing."
    return false
  }
  finder.leave id
  true
}

fn modal -> bool = naming != 0 || warning.len > 0

fn customize p ref Page = {
  naming = p.id
  namefield = std.ui.Field { }
  let _ = std.ui.set (ref namefield) input ""
  grab = true
}

fn create = {
  let origin = frame.CODE - naming
  let pin = pages[origin].pin
  let file = pages[origin].file
  let entry = pages[origin].entry
  let selected = pages[origin].selected
  var name = look.words "private-"
  for c in input[0..namefield.len] {
    if c == 32 || c == 45 then {
      if name[name.len - 1] != 45 then push name 45
    } else if c >= 65 && c <= 90 then push name (c + 32) else if c >= 97 && c <= 122 || c >= 48 && c <= 57 then push name c else {
      data.add128 (ref warning) "Use letters, numbers, spaces and hyphens."
      return
    }
  }
  if name.len == 8 || name[name.len - 1] == 45 then {
    data.add128 (ref warning) "End the branch name with a letter or number."
    return
  }
  for i in 0..WINDOWS {
    if frame.index (frame.CODE - i) >= 0 && data.same pages[i].branch name then {
      data.add128 (ref warning) "That branch is already open. Choose another name."
      return
    }
  }
  for branch in programs.branches {
    if data.same branch name then {
      data.add128 (ref warning) "That name is taken. Open the branch from Programs or choose a new name."
      return
    }
  }
  let id = slot ()
  if id == 0 then return
  let p = begin id pin file name
  p.entry = entry
  p.selected = selected
  naming = 0
  std.ui.letgo ()
  ask p Creating
}

fn dialog = {
  use std.ui
  for i in 0..ui.keyn {
    if ui.keyevents[i].logical == ui.KEY_ESC then {
      ui.used (i + 1)
      naming = 0
      trim warning
      ui.letgo ()
      ui.again ()
      return
    }
  }
  ui.press 683 { overlay = true, w = ui.FILL, h = ui.FILL, across = ui.Center, along = ui.Center, color = look.SHADE } {
    ui.box { w = ui.min 476 ui.winw, radius = 5, clip = true, color = look.colors.chrome, shadow = 24, shadowy = 12, shadowcolor = look.SHADOW, border = 0.5, bordercolor = look.colors.outline } {
      ui.box { w = ui.FILL, h = 24, along = ui.Center, across = ui.Center, color = look.colors.titlebar } {
        ui.title (if naming == 0 then "Source" else if standalone (page naming) then "Customize Program" else "Customize Sketch") look.colors.text
      }
      ui.box { w = ui.FILL, pad = 20, gap = 14 } {
        var submit = false
        if naming != 0 then {
          let p = page naming
          files.heading "Start a private branch"
          ui.box { row = true, w = ui.FILL, gap = 12, across = ui.Center } {
            ui.box { w = 64 } { ui.text "Base" look.colors.quiet }
            ui.label (std.base58.encode p.pin) look.colors.text 11 false
          }
          ui.box { row = true, w = ui.FILL, gap = 12, across = ui.Center } {
            ui.box { w = 64 } { ui.text "Branch" look.colors.quiet }
            if grab then {
              ui.grab ()
              grab = false
            }
            submit = ui.latin.field 1 (ref namefield) input { w = ui.FILL, pad = 6, color = look.colors.window, radius = 3 } look.colors.text "Branch name" look.colors.quiet (ui.latin.medium ()) { what gesture text =>
              if what == ui.edit.PASTE then clip.sourcepaste gesture
              what != ui.edit.PASTE && clip.publish text
            }
          }
          ui.para (if standalone p then "Try your edits in a separate window. The original program stays unchanged." else "You can edit this draft without changing the original program or any existing drawings.") look.colors.text
        }
        if warning.len > 0 then ui.para warning look.colors.text
        ui.box { w = ui.FILL, row = true, gap = 8, along = ui.End } {
          if look.button 3 (if naming == 0 then "OK" else "Cancel") false then {
            naming = 0
            trim warning
            ui.letgo ()
            ui.again ()
          } else if naming != 0 && (look.button 4 "Create Branch" true || submit) then {
            trim warning
            create ()
            ui.again ()
          }
        }
      }
    }
  }
}

fn row key int, name str, icon std.ui.icons.Icon, depth int, marked bool, active bool -> bool = {
  use std.ui
  let ink = look.ink (marked && active)
  let item = ui.press key { w = ui.FILL, row = true, h = 26, padx = 8, gap = 6, across = ui.Center, radius = 4, color = (if marked then if active then look.colors.accent else look.colors.selected else 0), hover = (if marked then if active then look.colors.accent else look.colors.selected else look.colors.hover) } {
    if depth > 0 then ui.rect { w = depth * 12 }
    look.icon icon (look.ink (marked && active))
    files.caption name ink
  }
  item.clicked
}

fn sidebar p ref Page, width int, h int = {
  use std.ui
  let active = frame.front () == p.id
  let saved = p.branch.len == 0
  ui.box { w = width, h = ui.FILL, clip = true } {
    use std.ui.icons
    ui.box { w = ui.FILL, h = 40, padx = 10, gap = 6, row = true, across = ui.Center } {
      if files.navbutton 31 icons.ChevronUp (p.folder.len > 0 && p.step == Idle && !p.editing) then request p Listing (source.space p.folder)
      if look.button 32 "Programs" false then {
        files.reveal (files.bywindow frame.FILES) (if standalone p then files.PROGRAMS else files.SKETCH)
        frame.open frame.FILES
      }
    }
    ui.box { w = ui.FILL, pad = 6 } {
      if saved then {
        if row 41 (if p.space != 0 then "Draft revision" else "Saved program") icons.Lock 0 p.overview active then ask p Entry
      } else if row 42 "Private branch" icons.Branch 0 false active && !p.editing then ask p Reading
      if row 43 "Code" icons.Binary 0 false active then request p Listing ""
      var s = 0
      var depth = 1
      while s < p.folder.len {
        var e = s
        while e < p.folder.len && p.folder[e] != 46 { e = e + 1 }
        if row (50 + s) p.folder[s..e] icons.FolderOpen (look.min 4 depth) false active then request p Listing p.folder[0..e]
        s = e + 1
        depth = depth + 1
      }
    }
    if p.scrollto >= 0 then {
      ui.rowto p.scrollto
      p.scrollto = -1
    }
    ui.list 45 { w = ui.FILL, h = ui.FILL, maxh = h, padx = 6 } p.offsets.len 26 { i =>
      let s = p.offsets[i]
      let line = p.contents[s..real.lineend p.contents s]
      if real.starts line "namespace " then {
        let path = line[10..real.wordend line 10]
        if row (700 + i) (source.last path) icons.Folder 2 false active then request p Listing path
      } else {
        let a = real.wordend line 65 + 1
        if a < line.len then {
          let name = line[a..real.wordend line a]
          let marked = !p.overview && data.same name (source.last p.selected) && data.same p.folder (source.space p.selected)
          if row (700 + i) name (if real.starts line[65..line.len] "fn " then icons.Fn else icons.Binary) 2 marked active && p.folder.len + name.len + 1 <= 585 then {
            var path = p.folder
            if path.len > 0 then push path 46
            for c in name { push path c }
            request p Showing path
          }
        }
      }
    }
  }
}

-- A line can be as large as the desktop's entire text budget.
-- Page by fragments of at most 256 bytes, keeping real line numbers.
-- Use the renderer's decoder. It consumes a raw byte on its own
-- and keeps an adjacent valid character whole.
fn lines code str, first int, limit int, width int -> bool = snippet code first limit width look.colors.well

fn snippet code str, first int, limit int, width int, color u64 -> bool = {
  use std.ui
  var start = 0
  ui.box { w = ui.FILL, pad = 14, gap = 3, color = color, radius = 4, border = 0.5, bordercolor = look.colors.rule } {
    var line = 0
    var part = 0
    var comment = false
    while start < code.len && part < first + limit {
      var end = start
      while end < code.len && code[end] != 10 {
        let _, size = std.text.codepoint code[0..code.len] end
        if end + size > start + 256 then break
        end = end + size
      }
      let continued = start > 0 && code[start - 1] != 10
      if !continued then comment = real.starts code[start..end] "--"
      if part >= first then {
        ui.box { w = ui.FILL, row = true, gap = 12 } {
          ui.box { w = 25 } {
            if continued then ui.label "..." look.colors.faint 11 false else ui.label (look.num "" (line + 1)) look.colors.faint 11 false
          }
          let text = code[start..end]
          let _ = ui.latin.line text (if comment then look.colors.quiet else look.colors.text) (look.max 30 (width - 68)) (std.text.variation.coord 430)
        }
      }
      part = part + 1
      start = end
      if start < code.len && code[start] == 10 then {
        start = start + 1
        line = line + 1
      }
    }
  }
  start < code.len
}

fn definition p ref Page, width int = {
  use std.ui
  let limit = if p.overview then 9 else 24
  let more = lines p.code[0..p.field.len] p.first limit width
  if more || p.first > 0 then ui.box { row = true, w = ui.FILL, gap = 8, pady = 5 } {
    if p.overview then {
      if look.button 72 "Show Full Definition" false then request p Showing p.entry
    } else {
      if p.first > 0 && look.button 73 "Previous" false then {
        p.first = look.max 0 (p.first - limit)
        ui.again ()
      }
      if more && look.button 74 "Next" false then {
        p.first = p.first + limit
        ui.again ()
      }
    }
  }
}

fn running p ref Page = {
  programs.load ()
  for i in 0..files.VIEWS {
    use std.ui
    let app = ref launch.windows[i]
    if app.scene == 0 || !data.same app.branch p.branch then continue
    files.rule ()
    ui.title "Running trial" look.colors.text
    ui.para (std.base58.encode app.hash) look.colors.quiet
    ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
      if look.button (2200 + i * 2) "Show Window" false then frame.open (frame.APP - i)
      if finder.kept app.hash then ui.text "Kept offline" look.colors.quiet else if !programs.requested && sharing.phase == sharing.Closed then {
        if look.button (2201 + i * 2) "Keep Offline" false then sharing.pin app.hash false
      }
    }
  }
}

fn view p ref Page, w int, h int = {
  use std.ui
  let saved = p.branch.len == 0
  let side = if w >= 720 then 247 else 176
  ui.box { w = ui.FILL, h = ui.FILL, row = true } {
    sidebar p side h
    ui.rect { w = 1, h = ui.FILL, color = look.colors.chromerule }
    ui.box { w = ui.FILL, h = ui.FILL, clip = true } {
      ui.box { w = ui.FILL, row = true, h = 40, padx = 16, gap = 8, across = ui.Center } {
        look.icon (if saved then ui.icons.Lock else ui.icons.Branch) look.colors.text
        ui.cuttitle (if p.space != 0 then "Draft revision" else if saved then "Saved program" else "Private branch") look.colors.text ui.Start
        if p.step != Idle then ui.text (if p.step == Saving then "Saving..." else if p.step == Testing then "Checking draft..." else "Loading...") look.colors.quiet else if saved && p.field.len > 0 then {
          if (p.space == 0 || w - side >= 358) && look.button 5 "Customize..." (p.space == 0) then customize p
          if p.space != 0 && look.button 19 "Show Branch" true then sources.returnto p.space
        } else if p.editing then {
          if look.button 6 "Cancel" false then {
            p.editing = false
            p.field.len = 0
            ask p Reading
          }
          if look.button 7 "Save Draft" true && p.step == Idle then ask p Saving
        } else if !saved && p.field.len > 0 then {
          if launch.owner == p.id then {
            ui.text "Preparing..." look.colors.quiet
            if look.button 16 "Cancel" false then launch.cancel ()
          } else if standalone p && sharing.receiving () && finder.owner == p.id then sharing.progress () else {
            if !(trial.preparing () && data.same trial.branch p.branch) && look.button 8 "Edit Definition" false then {
              p.editing = true
              p.focus = true
              tell p ""
            }
            if standalone p then {
              if launch.owner == 0 && sharing.phase == sharing.Closed && look.button 18 "Try Privately" true then ask p Testing
            } else if files.available () then trial.button p
          }
        }
      }
      ui.box { w = ui.FILL, h = ui.FILL, clip = true, color = look.colors.window } {
        if p.note.len > 0 then ui.box { w = ui.FILL, pad = 12, gap = 6, color = look.colors.well } {
          ui.para p.note look.colors.text
          if !p.editing && p.step == Idle && !data.same p.note "Draft saved." then ui.box { row = true, gap = 6 } {
            if look.button 11 "Reload" false then ask p (if saved then Entry else Reading)
            if saved && p.field.len == 0 && !sharing.receiving () && look.button 14 "Keep Offline" false then sharing.pin p.pin false
          }
        }
        ui.key (if p.editing then 99 else 100 + int p.field.version + p.first)
        ui.box { w = ui.FILL, h = ui.FILL, scroll = true, pad = 20, gap = 14 } {
          ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
            ui.cuttitle (if p.selected.len > 0 then p.selected else "Source") look.colors.text ui.Start
            ui.label (if saved then "Read only" else if p.editing then "Editing" else "Local draft") look.colors.quiet 11 false
          }
          if saved then ui.para (std.base58.encode p.pin) look.colors.quiet else if !p.editing then {
            if standalone p then ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
              ui.cut (finder.title p.entry) look.colors.quiet ui.Start
              ui.label "From" look.colors.quiet 11 false
              ui.label (look.short (std.base58.encode p.pin)) look.colors.quiet 11 false
              if look.button 17 "Show Base" false then show p.pin 0
            } else ui.para (std.base58.encode p.draft.root) look.colors.quiet
          }
          if p.file > 0 && files.findfile p.file >= 0 && p.overview then {
            files.rule ()
            ui.title "Opened from" look.colors.text
            let origin = ui.press 12 { row = true, w = ui.FILL, h = 32, gap = 8, across = ui.Center, hover = look.colors.hover, radius = 4 } {
              look.icon ui.icons.File look.colors.text
              files.filename (files.findfile p.file) look.colors.text
              look.icon ui.icons.ChevronRight look.colors.text
            }
            if origin.clicked then files.home p.file
          }
          if p.editing && p.step == Idle then {
            if p.focus then {
              ui.grab ()
              p.focus = false
            }
            let save = ui.latin.field 10 (ref p.field) p.code { w = ui.FILL, h = look.max 100 (h - 206), pad = 12, color = look.colors.well, radius = 4 } look.colors.text "Definition" look.colors.quiet (ui.latin.medium ()) { what gesture text =>
              if what == ui.edit.PASTE then clip.sourcepaste gesture
              what != ui.edit.PASTE && clip.publish text
            }
            if save then ask p Saving
          } else if p.field.len > 0 && !p.editing then {
            files.rule ()
            ui.title "Source" look.colors.text
            definition p (w - side - 40)
            if !saved && standalone p then running p
            if p.overview && std.ap.equal p.pin files.source then {
              if row 13 "sketch.client.radius" ui.icons.Fn 0 false false then request p Showing "sketch.client.radius"
            }
            if p.overview && p.space != 0 then {
              files.rule ()
              let t = (sources.node (sources.node p.space).root).thread
              ui.title data.threads[t].name look.colors.text
              ui.para "This is the revision the window opened. Later edits stay on the branch." look.colors.quiet
            } else if p.overview then {
              files.rule ()
              ui.title "Project history" look.colors.text
              ui.para "This saved program includes its code and dependencies. Customize starts a private branch here. Editing the original requires its project and write access." look.colors.quiet
            }
          } else if p.step == Idle && p.note.len == 0 then ui.para "Choose a definition under Code." look.colors.quiet
        }
      }
    }
  }
}

fn paste text str, overflow bool = {
  use std.ui
  if trial.phase == trial.Keep && clip.asked (ref trial.field) then {
    if overflow || !ui.paste (ref trial.field) trial.input text then {
      trim trial.message
      data.addtext (ref trial.message) "Could not paste this name."
      ui.again ()
    }
  } else if naming != 0 && clip.asked (ref namefield) then {
    if overflow || !ui.paste (ref namefield) input text then {
      trim warning
      data.add128 (ref warning) (if overflow then "Paste is too long for this branch name." else "Could not paste this name.")
      ui.again ()
    }
  } else if frame.iscode (frame.front ()) then {
    let p = page (frame.front ())
    if p.editing && p.step == Idle && clip.asked (ref p.field) then {
      if overflow then tell p "Paste is too large for this definition." else if !ui.paste (ref p.field) p.code text then tell p "Could not paste this text."
    }
  }
}
