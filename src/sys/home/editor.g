-- A field is a window on a whole namespace. Source checks the base
-- and working tree before loading, replacing or committing a draft.
const LIMIT int = 65536

type Phase = enum#u32 Closed#0 | Reading#1 | Opening#2 | Loading#3 | Editing#4 | Saving#5 | Building#6 | Choosing#7 | Starting#8 | Failed#9 | Reviewing#10 | Confirm#11 | Committing#12 | Running#13 | Viewing#14

global phase Phase = Closed
global draft real.Draft
global namespace buffer 592 byte
global session buffer 64 byte
global branch buffer 64 byte
global truncated bool
global field std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI }
global code arr LIMIT byte
global saved int
global wantkeys bool
global keyboard bool
global shift bool
global symbols bool
global build bool
global message buffer 512 byte
global noted int
global digest buffer 64 byte
global target data.Cell
global viewing bool
global expected buffer 64 byte

-- STARTED supplies the identity. Never infer the tree from a client
-- label, nor transfer it to a subsequent occupant of the same slot.
type Preview = rec
  cell int,
  incarnation u64,
  name buffer 592 byte,
  root arr 32 byte

global previews buffer 64 Preview

fn preview cell int, inc u64 -> int = {
  for i in 0..previews.len {
    if previews[i].cell == cell && previews[i].incarnation == inc then return i
  }
  -1
}

fn refresh = {
  var kept = buffer 64 Preview
  for p in previews {
    for i in 0..real.nfresh {
      if real.fresh[i].id != p.cell || real.fresh[i].incarnation != p.incarnation then continue
      push kept p
      trim real.fresh[i].label
      data.add (ref real.fresh[i].label) p.name
      data.add (ref real.fresh[i].label) " preview "
      data.add (ref real.fresh[i].label) (look.short (std.base58.encode p.root))
      break
    }
  }
  previews = kept
}

fn inspect i int = {
  let p = previews[i]
  viewing = true
  trim branch
  namespace = p.name
  draft.root = p.root
  length = 0
  ask Loading
}

-- A named run identifies a location, not an installed program.
-- Read the definition there on demand, without opening an edit session.
fn currententry row ref data.Cell = {
  viewing = true
  branch = row.follows
  namespace = real.key row.program
  length = 0
  ask Loading
}

fn eligible c int -> bool = {
  let row = data.cells[c]
  data.live && data.management && row.named && !row.role && !row.home && row.id == row.share && real.ends row.program ".main"
}

fn dirty -> bool = saved != std.ui.edit.edits
fn runtime -> bool = data.same namespace "sys.runtime"

fn note text str = {
  noted = std.ui.edit.edits
  trim message
  data.addtext (ref message) text
  std.ui.again ()
}

fn fail reason str = {
  note reason
  if phase == Saving || phase == Running || phase == Building || phase == Reviewing || phase == Committing then {
    phase = Editing
    wantkeys = true
  } else if phase == Starting then phase = Choosing else phase = Failed
}

-- One request at a time. No input changes its parameters until DONE.
fn ask step Phase = {
  phase = step
  trim message
  if !real.queue real.AskEditor (int (u32 step)) "" "" "" then fail "Home is busy. Try again."
  std.ui.again ()
}

fn open c int, name str, t int = {
  viewing = false
  trim expected
  target = if c >= 0 then data.cells[c] else data.Cell { id = -1 }
  trim namespace
  for b in name { push namespace b }
  let origin = if t == data.MAIN || t == data.STABLE && sources.tips[1].state == data.Filled || data.hasref[t] || data.hassession[t] then t else data.MAIN
  branch = data.refname origin
  session = data.sessionname origin
  if origin == data.MAIN then session = look.words (if runtime () then "home-runtime" else "home-main")
  if origin == data.STABLE then session = look.words "home-stable"
  trim digest
  ask Opening
}

-- A later read-only inspection must not keep this draft open in llm.release.
fn close = {
  phase = Closed
  trim session
  keyboard = false
  symbols = false
  shift = false
  std.ui.letgo ()
  std.ui.again ()
}

fn sendone g ref std.gateway.Gateway -> bool = {
  use std.gateway
  if viewing && branch.len > 0 then return gateway.source g gateway.SourceShow gateway.SOURCE_DEFINITION "" branch namespace "" ""
  if viewing then return gateway.sourceat g gateway.SourceShow (gateway.SOURCE_NAMESPACE | gateway.SOURCE_TREE) "" "" namespace "" "" 0 draft.root
  let check = sha256 (encode draft)
  match phase {
    Reading => gateway.source g gateway.SourceSessions 0 session "" "" "" ""
    Opening => gateway.source g gateway.SourceOpen gateway.SOURCE_RESUME session branch "" "" ""
    Loading => gateway.sourceat g gateway.SourceShow (gateway.SOURCE_IF_SESSION | gateway.SOURCE_NAMESPACE) session branch namespace "" "" 0 check
    Saving => gateway.sourceat g gateway.SourceReplaceAll gateway.SOURCE_IF_SESSION session branch namespace "" document[0..length] 0 check
    Reviewing => gateway.sourceat g gateway.SourceDiff gateway.SOURCE_IF_SESSION session branch "" "" "" 0 check
    Committing => gateway.sourceat g gateway.SourceCommit gateway.SOURCE_IF_SESSION session branch "" "" "Edit source in Home" 0 check
    Building => gateway.sourceat g gateway.SourceBuild (gateway.SOURCE_RUNTIME | gateway.SOURCE_IF_ROOT) "" session "" "" "" 0 draft.root
    Running => {
      var full = buffer 592 byte
      for b in namespace { push full b }
      for b in ".main" { push full b }
      gateway.launch g full branch session check
    }
    Starting => gateway.restart g target.program target.follows digest (u64 target.id) target.incarnation
    _ => false
  }
}

-- A conflicting commit has already saved a merge session. It no
-- longer accepts ordinary edits, even after closing and reopening.
fn pending = {
  phase = Failed
  note "Source saved a pending merge. Check it with garden src conflicts "
  data.addtext (ref message) session
  data.addtext (ref message) ". Resolve the draft and commit it before reopening."
}

fn answer result int, text str, err str = {
  if phase == Committing && result == 3 then {
    data.touched session
    pending ()
    return
  }
  if result < 0 || phase != Starting && phase != Running && result != 0 then {
    if viewing then {
      fail (if branch.len > 0 then "The current definition is unavailable at this location." else "The source for this preview is unavailable.")
      return
    }
    if err.len > 0 then fail err else if phase == Starting && result == -8 then fail "That cell ended or was replaced. Choose a running cell." else if phase == Starting && result == std.gateway.ROLE then fail "System cells and apps with service grants cannot be replaced here." else fail (look.num "Request refused with status " result)
    return
  }
  if phase == Opening then {
    data.touched session
    ask Reading
  } else if phase == Reading then {
    let n = branch.len
    if text.len != n + 196 || !data.same text[0..n] branch || !look.ishex text[n + 1..n + 65] || !look.ishex text[n + 66..n + 130] || !look.ishex text[n + 131..n + 195] then {
      fail "This session does not match the selected branch."
      return
    }
    if !data.same text[n + 131..n + 195] real.ZERO_HASH then {
      pending ()
      return
    }
    draft = real.Draft { look.unhex text[n + 1..n + 65], look.unhex text[n + 66..n + 130] }
    if expected.len > 0 && !data.same draft.base (look.unhex expected) then {
      fail "This draft has a different base. Refresh the ref or resume the earlier draft in Project Tools."
      return
    }
    length = 0
    ask Loading
  } else if phase == Loading then loaded () else if phase == Reviewing then {
    if text.len == 0 then fail "No changes to commit." else {
      note text
      truncated = text.len > 512
      phase = Confirm
    }
  } else if phase == Committing then {
    data.touched ""
    close ()
  } else if phase == Starting || phase == Running then {
    if real.started != result || real.incarnation == 0 then {
      fail "Could not confirm which cell started."
      return
    }
    if phase == Running && previews.len < 64 then {
      push previews Preview { result, real.incarnation, namespace, draft.root }
    }
    data.runcell = result
    data.runinc = real.incarnation
    data.cellsagain ()
    close ()
  } else {
    if text.len < 65 || phase != Saving && text.len != 65 || text[64] != 10 || !look.ishex text[0..64] then {
      fail "Expected a complete build or draft hash."
      return
    }
    if phase == Saving then {
      draft.root = look.unhex text[0..64]
      saved = std.ui.edit.edits
      data.touched session
      wantkeys = true
      phase = Editing
      if build then ask Building else if text.len > 65 then note text[65..text.len] else note "Draft saved."
    } else if phase == Building then {
      if !data.management then {
        phase = Editing
        wantkeys = true
        note "Built runtime "
        data.addtext (ref message) text[0..64]
      } else {
        digest = look.words text[0..64]
        phase = Choosing
        data.cellsagain ()
      }
    }
  }
}

-- Replace the release we just consumed with a key ahead of any later
-- tap. The field reads it before a new caret position or page change.
fn typekey logical u32, mods u32, s str = {
  use std.ui
  var key = ui.Key { logical = logical, modifiers = mods, time = u64 (monotime ()), textsize = u32 s.len }
  for i in 0..s.len { key.text[i] = s[i] }
  assert ui.inputn < ui.INPUTS
  var n = ui.inputn
  while n > 0 {
    ui.inputs[n] = ui.inputs[n - 1]
    n = n - 1
  }
  ui.inputs[0] = ui.Input { kind = ui.KeyInput, key = key }
  ui.inputn = ui.inputn + 1
  wantkeys = true
  shift = false
  ui.again ()
}

fn keybutton id int, s str, active bool -> bool = {
  use std.ui
  let p = ui.press id { w = ui.FILL, h = 36, along = ui.Center, across = ui.Center, color = (if active then look.colors.accent else look.colors.button), pressed = look.colors.titlebar, radius = 6 } {
    ui.label s (look.ink active) 14 false
  }
  p.clicked
}

fn keyrow base int, chars str = {
  std.ui.box { row = true, w = std.ui.FILL, gap = 4 } {
    for i in 0..chars.len {
      if keybutton (base + i) chars[i..i + 1] false then typekey (u32 chars[i]) 0 chars[i..i + 1]
    }
  }
}

fn keys = {
  use std.ui
  ui.box { w = ui.FILL, gap = 4 } {
    keyrow 820 (if shift then "!@#$%^&*()" else "1234567890")
    if symbols then {
      keyrow 830 "[]{}<>+=-_"
      keyrow 840 ":;.,/\\|?~"
      keyrow 850 "'\"`!@#$%^&"
    } else {
      keyrow 830 (if shift then "QWERTYUIOP" else "qwertyuiop")
      keyrow 840 (if shift then "ASDFGHJKL" else "asdfghjkl")
      keyrow 850 (if shift then "ZXCVBNM,." else "zxcvbnm._")
    }
    ui.box { row = true, w = ui.FILL, gap = 4 } {
      if keybutton 860 "Shift" shift then {
        shift = !shift
        ui.again ()
      }
      if keybutton 861 (if symbols then "ABC" else "#+=") symbols then {
        symbols = !symbols
        shift = false
        ui.again ()
      }
      if keybutton 862 "Left" false then typekey ui.KEY_LEFT 0 ""
      if keybutton 863 "Right" false then typekey ui.KEY_RIGHT 0 ""
      if keybutton 864 "Space" false then typekey 32 0 " "
      if keybutton 865 "Return" false then typekey ui.KEY_ENTER 0 ""
      if keybutton 866 "Backspace" false then typekey ui.KEY_BACKSPACE 0 ""
      if keybutton 867 "Undo" false then typekey ui.edit.KEY_Z ui.edit.META ""
    }
  }
}

fn edit = {
  use std.ui
  if pages > 1 then ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
    if page > 0 && look.button 811 "Previous" false && flush () then show (page - 1)
    var count = look.num "Part " (page + 1)
    data.add (ref count) (look.num " of " pages)
    ui.text count look.colors.text
    if page + 1 < pages && look.button 812 "Next" false && flush () then show (page + 1)
  }
  if viewing then {
    ui.para document[offsets[page]..offsets[page + 1]] look.colors.text
    return
  }
  if wantkeys then {
    ui.grab ()
    wantkeys = false
  }
  let room = ui.winh - 265 - (if keyboard then 208 else 0)
  let _ = ui.latin.field 813 (ref field) code { w = ui.FILL, h = look.max 80 (look.min 440 room), pad = 12, color = look.colors.path, radius = look.ROUND } look.colors.text "Enter G source" look.colors.quiet (ui.latin.medium ()) { what gesture text =>
    if what == ui.edit.PASTE then clip.requestpaste gesture
    what != ui.edit.PASTE && clip.publish text
  }
  if keyboard then keys ()
  if noted != ui.edit.edits then trim message
}

fn choose = {
  use std.ui
  data.wantcells ()
  ui.text "Select one running cell" look.colors.text
  ui.para "Restart rebuilds its program at the listed revision and reopens its committed data. Other cells keep their runtime." look.colors.prose
  var count = 0
  ui.box { w = ui.FILL, maxh = look.max 92 (look.min 248 (ui.winh - 300)), scroll = true, gap = 4 } {
    for c in 0..data.ncells {
      if eligible c then {
        let row = data.cells[c]
        count = count + 1
        let active = row.id == target.id && row.incarnation == target.incarnation
        look.row (820 + row.id) 0 active false { p =>
          if p.clicked then {
            target = row
            trim message
            ui.again ()
          }
          ui.box { w = ui.FILL } { ui.cut row.program (look.ink active) ui.Start }
          ui.cut row.follows (if active then look.colors.accenttext else look.colors.prose) ui.End
          ui.text (look.num "Cell " row.id) (if active then look.colors.accenttext else look.colors.prose)
        }
      }
    }
    if count == 0 then ui.para "Run a named G program from Source first." look.colors.prose
  }
}

-- Split large files near newlines between 16 and 32 KiB, leaving
-- room for edits. Long lines split at a UTF-8 boundary. The offsets
-- refer to the entire draft including edits on earlier pages.
global document arr std.gateway.NAMESPACE_MAX byte

global length int

-- Read-only pages also bound the number of paragraphs drawn per
-- frame. Even a page of empty lines fits the kit's element limit.
global offsets arr 1025 int

global pages int
global page int

fn receive part str = {
  if length < 0 then return
  if part.len > std.gateway.NAMESPACE_MAX - length then {
    length = -1
    return
  }
  for b in part {
    document[length] = b
    length = length + 1
  }
}

fn show n int = {
  page = n
  if viewing then {
    phase = Viewing
    return
  }
  assert std.ui.set (ref field) code document[offsets[n]..offsets[n + 1]]
  field.anchor = 0
  field.caret = 0
  wantkeys = true
  phase = Editing
}

fn loaded = {
  if length < 0 then {
    fail "This namespace is larger than one Source request."
    return
  }
  pages = 0
  let limit = if viewing then 2048 else 32768
  var pos = 0
  loop {
    var end = length
    if end - pos > limit then {
      end = pos + limit
      while end > pos + limit / 2 && document[end - 1] != 10 { end = end - 1 }
      if end == pos + limit / 2 then {
        end = pos + limit
        while end > pos && document[end] & 192 == 128 { end = end - 1 }
      }
    }
    pages = pages + 1
    offsets[pages] = end
    if end == length then break
    pos = end
  }
  saved = std.ui.edit.edits
  show 0
}

fn flush -> bool = {
  if viewing then return true
  let start = offsets[page]
  let end = offsets[page + 1]
  let change = field.len - (end - start)
  if length + change > std.gateway.NAMESPACE_MAX then {
    note "The namespace no longer fits in a Source request."
    return false
  }
  if change > 0 then {
    var i = length
    while i > end {
      i = i - 1
      document[i + change] = document[i]
    }
  } else if change < 0 then for i in end..length {
    document[i + change] = document[i]
  }
  for i in 0..field.len { document[start + i] = code[i] }
  length = length + change
  for i in page + 1..pages + 1 { offsets[i] = offsets[i] + change }
  true
}

fn actions = {
  use std.ui
  ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
    if look.button 801 (if phase == Editing && dirty () then "Discard edits" else "Close") false then close ()
    ui.rect { w = ui.FILL }
    if phase == Editing then {
      if dirty () then {
        if look.button 802 "Save draft" false && flush () then {
          build = false
          ask Saving
        }
      } else if look.button 806 "Commit draft..." false then ask Reviewing
      if !dirty () && (data.preview || data.management) && namespace.len > 0 && namespace.len + 5 < 592 && !runtime () && look.button 808 "Run" true then {
        ask Running
      }
      if runtime () && look.button 803 "Build runtime" true then {
        build = true
        if !dirty () then ask Building else if flush () then ask Saving
      }
    } else if phase == Choosing || phase == Confirm then {
      if look.button 804 "Back" false then {
        trim digest
        trim message
        phase = Editing
        wantkeys = true
        ui.again ()
      }
      if phase == Confirm && look.button 807 "Commit" true then ask Committing
      let c = data.cellindex target.id
      if phase == Choosing && c >= 0 && data.cells[c].incarnation == target.incarnation && look.button 805 "Restart cell" true then {
        ask Starting
      }
    }
  }
}

fn view = {
  use std.ui
  let idle = phase == Viewing || phase == Editing || phase == Choosing || phase == Failed || phase == Confirm
  if idle && !(phase == Editing && dirty ()) then for i in 0..ui.keyn {
    if ui.keyevents[i].logical == ui.KEY_ESC then {
      ui.used (i + 1)
      close ()
      return
    }
  }
  ui.press 754 { overlay = true, w = ui.FILL, across = ui.Center, along = ui.Center, color = 0x38CD000000000000 } {
    ui.box { w = look.min 800 ui.winw, maxh = ui.winh, scroll = true, pad = 20, gap = 12, color = look.colors.window, radius = look.CARDROUND } {
      ui.box { row = true, w = ui.FILL, across = ui.Center, gap = 8 } {
        ui.box { w = ui.FILL } {
          ui.cut (if namespace.len == 0 then "prelude" else namespace[0..namespace.len]) look.colors.text ui.Start
        }
        if phase == Editing && look.button 814 (if keyboard then "Hide keys" else "Keys") keyboard then {
          keyboard = !keyboard
          if keyboard then {
            ui.edit.bind (ref field) code (ui.latin.medium ())
            ui.edit.headready code
            ui.rowto (ui.edit.headrow ())
            ui.edit.unbind (ref field)
          }
          wantkeys = true
          ui.again ()
        }
        if viewing then {
          if branch.len > 0 then ui.text branch look.colors.prose else ui.text (std.base58.encode draft.root) look.colors.prose
        } else if digest.len > 0 then ui.text (look.short (look.sourcehash digest)) look.colors.prose else ui.text session look.colors.prose
      }
      if phase == Viewing && branch.len > 0 then ui.para "Current source. This definition may have changed since the cell started." look.colors.prose
      if phase == Editing || phase == Viewing then edit () else if phase == Choosing then choose () else if phase == Confirm then {
        ui.text "Commit all saved changes in this draft?" look.colors.text
        look.kv "Branch" branch 60 look.colors.prose
        if truncated then ui.text "Only the first changes are shown." look.colors.prose
      } else if phase != Failed then {
        let status = match phase {
          Building => "Building runtime..."
          Running => "Building and opening the draft..."
          Starting => "Linking and restarting cell..."
          Saving => "Saving draft..."
          Committing => "Committing draft..."
          _ => "Reading source..."
        }
        ui.text status look.colors.prose
      }
      if message.len > 0 then ui.para message look.colors.text
      if idle then actions ()
    }
  }
}
