-- Search the committed main ref independently of the active Source
-- window. A name resolves once per selection. All actions use its hash.
type Item = rec name buffer 128 byte, hash arr 32 byte

type Page = rec
  field std.ui.Field,
  input arr 128 byte,
  query buffer 128 byte,
  focus bool,
  keyed bool,
  item Item,
  shared bool,
  pinned bool,
  message buffer 512 byte

global pages arr files.BROWSERS Page
global local buffer 128 Item
global pins buffer 64 Item
global loading bool
global problem bool
global owner int

fn page window int -> ref Page = ref pages[frame.FILES - window]

fn note window int, message str = {
  let p = page window
  trim p.message
  data.addtext (ref p.message) message
  std.ui.again ()
}

fn refresh = {
  programs.refresh ()
  if loading then return
  loading = real.queue real.AskCatalog 0 "" "main" ""
  problem = !loading
}

fn received result int, text str = {
  loading = false
  problem = result != 0 || real.cut
  if result != 0 then return
  trim local
  var s = 0
  while s < text.len {
    let end = real.lineend text s
    let line = text[s..end]
    if real.starts line "fn " && real.ends line " std.start.Grants" then {
      let name = line[3..real.wordend line 3]
      if real.ends name ".main" then {
        if name.len > 128 || local.len == 128 then problem = true else {
          var item = Item { }
          data.add128 (ref item.name) name
          push local item
        }
      }
    }
    s = end + 1
  }
}

fn kept hash arr 32 byte -> bool = {
  for item in pins { if std.ap.equal hash item.hash then return true }
  false
}

fn title name str -> buffer 64 byte = {
  let end = if real.ends name ".main" then name.len - 5 else name.len
  var s = end
  while s > 0 && name[s - 1] != 46 { s = s - 1 }
  var label = buffer 64 byte
  for i in s..end {
    if label.len == 64 then break
    let c = name[i]
    push label (if c == 95 then 32 else if i == s && c >= 97 && c <= 122 then c - 32 else c)
  }
  label
}

fn lower c byte -> byte = if c >= 65 && c <= 90 then c + 32 else if c == 95 then 32 else c

fn matches name str, query str -> bool = {
  if query.len == 0 then return true
  if query.len > name.len then return false
  for s in 0..name.len - query.len + 1 {
    var n = 0
    while n < query.len && lower name[s + n] == lower query[n] { n = n + 1 }
    if n == query.len then return true
  }
  false
}

fn leave window int = {
  if launch.owner == window then launch.cancel ()
  if owner == window && sharing.finding () then sharing.cancel ()
}

fn choose window int, item Item = {
  leave window
  let p = page window
  p.item = item
  p.shared = false
  p.pinned = !std.ap.equal item.hash (arr 32 byte)
  note window ""
  if item.name.len > 0 && std.ap.equal item.hash (arr 32 byte) then {
    if !real.queue real.AskProgramHash window item.name "main" "" then note window "Home is busy. Select this program again."
  }
}

fn resolved window int, name str, result int, text str = {
  let p = page window
  if !data.same p.item.name name || !std.ap.equal p.item.hash (arr 32 byte) then return
  if result != 0 || text.len < 65 || text[64] != 32 || !look.ishex text[0..64] then return note window "This entry is no longer available. Refresh Programs."
  p.item.hash = look.unhex text[0..64]
}

-- Field.version tracks a replacement by the program. Typing and undo
-- can also change the query between descriptions, even at equal length.
fn filter window int = {
  let p = page window
  if data.same p.query p.input[0..p.field.len] then return
  trim p.query
  for i in 0..p.field.len { push p.query p.input[i] }
  choose window { }
}

fn inspect hash arr 32 byte, name str = {
  let p = page owner
  let _ = std.ui.set (ref p.field) p.input ""
  trim p.query
  p.item = Item { hash = hash }
  data.add128 (ref p.item.name) name
  p.shared = true
  p.pinned = false
  note owner ""
}

fn begin window int, choice sharing.Action = {
  note window ""
  prepare window choice (page window).item.hash
}

fn prepare window int, choice sharing.Action, hash arr 32 byte = {
  owner = window
  sharing.start choice
  data.add (ref sharing.root) (fs.shared.hex hash)
  sharing.submit ()
}

fn row item Item, selected bool, installed bool, key int -> bool = {
  use std.ui
  let hit = ui.press key { w = ui.FILL, row = true, h = 54, padx = 10, gap = 10, across = ui.Center, radius = 5, hover = look.colors.hover, color = (if selected then look.colors.chrome else look.colors.window) } {
    look.icon ui.icons.Window look.colors.text
    ui.box { w = ui.FILL, gap = 3 } {
      ui.cuttitle (title item.name) look.colors.text ui.Start
      ui.cutat item.name look.colors.quiet ui.Start (ui.latin.medium ()) (11 * 64)
    }
    if installed then ui.label (look.short (std.base58.encode item.hash)) look.colors.quiet 11 false else ui.label "main" look.colors.quiet 11 false
    ui.label (if installed then "Installed" else "Window") look.colors.quiet 11 false
    look.icon ui.icons.ChevronRight look.colors.text
  }
  hit.clicked
}

fn programslist pane ref files.Browser = {
  programs.load ()
  files.link pane files.SKETCH "Versions and drawings" ""
  for i in 0..pins.len {
    if row pins[i] false true (2000 + i) then {
      files.reveal pane files.FIND
      let p = page pane.window
      let _ = std.ui.set (ref p.field) p.input ""
      trim p.query
      choose pane.window pins[i]
    }
  }
  files.link pane files.FIND "Search programs or enter a source hash" ""
  if programs.problem then std.ui.para "Some installed programs could not be listed." look.colors.quiet
}

fn view pane ref files.Browser, w int = {
  use std.ui
  let window = pane.window
  let p = page window
  programs.load ()
  ui.box { w = ui.FILL, padx = 20, pady = 20, gap = 14 } {
    if p.focus && frame.front () == window && !dialog () then {
      ui.grab ()
      p.focus = false
    }
    let submit = ui.latin.field 201 (ref p.field) p.input { w = ui.FILL, pad = 7, color = look.colors.window, border = (if p.keyed then 1.5 else 0.5), bordercolor = (if p.keyed then look.colors.accent else look.colors.outline), radius = 2 } look.colors.text "Search programs" look.colors.quiet (ui.latin.medium ()) { what gesture text =>
      if what == ui.edit.PASTE then clip.requestpaste gesture
      what != ui.edit.PASTE && clip.publish text
    }
    look.keepkeyed (ref p.keyed)
    filter window
    let query = p.query
    var hits = buffer 192 int
    for i in 0..pins.len { if matches pins[i].name query then push hits (-1 - i) }
    for i in 0..local.len {
      if query.len == 0 && real.starts local[i].name "tests." then continue
      if matches local[i].name query then push hits i
    }
    if p.shared then {
      ui.box { w = ui.FILL, row = true, h = 54, gap = 10, padx = 10, across = ui.Center, radius = 5, color = look.colors.chrome } {
        look.icon ui.icons.Window look.colors.text
        ui.cuttitle (title p.item.name) look.colors.text ui.Start
        ui.label "By hash" look.colors.quiet 11 false
        if look.button 208 "Show All" false then choose window { }
      }
    } else if hits.len > 0 then {
      if p.item.name.len == 0 && !loading && !sharing.finding () then choose window (if hits[0] < 0 then pins[-1 - hits[0]] else local[hits[0]])
      ui.list 202 { w = ui.FILL, h = ui.min 162 (hits.len * 54) } hits.len 54 { j =>
        let index = hits[j]
        let item = if index < 0 then pins[-1 - index] else local[index]
        let selected = if index < 0 then p.pinned && std.ap.equal item.hash p.item.hash else !p.pinned && data.same p.item.name item.name
        if row item selected (index < 0) (2100 + j) then choose window item
      }
    } else if !loading && !problem then ui.text "No matching programs." look.colors.quiet
    if loading then ui.text "Checking local source..." look.colors.quiet
    if problem || programs.problem then ui.para "Some programs could not be listed. Try refreshing." look.colors.quiet
    files.rule ()
    let item = p.item
    if item.name.len > 0 then {
      ui.title (title item.name) look.colors.text
      ui.box { w = ui.FILL, gap = 2 } {
        files.property "Entry" item.name
        if !std.ap.equal item.hash (arr 32 byte) then {
          if w >= 500 then files.property "Revision" (std.base58.encode item.hash) else ui.para (std.base58.encode item.hash) look.colors.text
          files.property "Availability" (if kept item.hash then "Kept offline" else if p.shared then "On demand" else "Local source")
        } else if p.message.len == 0 then ui.text "Reading revision..." look.colors.quiet
        files.property "Grants" "One window"
        files.property "Files" "None"
        files.property "Network" "None"
      }
    }
    if p.message.len > 0 then ui.para p.message look.colors.text
    if submit then {
      ui.letgo ()
      ui.again ()
      if !std.ap.equal item.hash (arr 32 byte) && !dialog () && !sharing.receiving () && launch.owner == 0 then begin window sharing.Window
    }
  }
}

fn footer pane ref files.Browser, w int = {
  use std.ui
  let window = pane.window
  let item = (page window).item
  ui.box { w = ui.FILL, row = true, h = 48, padx = 12, gap = 7, across = ui.Center, along = ui.End } {
    if sharing.receiving () then sharing.progress () else if launch.owner != 0 then {
      var status = look.words "Preparing "
      data.add (ref status) launch.title
      data.add (ref status) "..."
      ui.cut status look.colors.quiet ui.End
      if look.button 207 "Cancel" false then launch.cancel ()
    } else {
      if look.button 203 "Open by Hash..." false then {
        owner = window
        sharing.enter sharing.Inspect
      }
      if !std.ap.equal item.hash (arr 32 byte) then {
        if w >= 438 && look.button 204 "Show Source" false then begin window sharing.Read
        if !kept item.hash && !programs.requested && w >= 350 && look.button 205 "Keep Offline" false then sharing.pin item.hash false
        if look.button 206 "Open on Laptop" true then begin window sharing.Window
      }
    }
  }
}
