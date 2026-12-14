-- A field is a window on a whole namespace. Source checks the base
-- and working tree before loading, replacing or committing a draft.
const LIMIT int = 65536

type Phase = enum#u32 Closed#0 | Reading#1 | Opening#2 | Loading#3 | Editing#4 | Saving#5 | Building#6 | Choosing#7 | Starting#8 | Failed#9 | Reviewing#10 | Confirm#11 | Committing#12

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
global build bool
global message buffer 512 byte
global noted int
global digest buffer 64 byte
global target data.Cell
global newcell int
global newinc u64

fn eligible c int -> bool = {
  let row = data.cells[c]
  data.live && !data.inspectonly && row.named && !row.role && !row.home && row.id == row.share && real.ends row.program ".main"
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
  if phase == Saving || phase == Building || phase == Reviewing || phase == Committing then {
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
  target = if c >= 0 then data.cells[c] else data.Cell { id = -1 }
  trim namespace
  for b in name { push namespace b }
  let origin = if t == data.MAIN || data.hasref[t] || data.hassession[t] then t else data.MAIN
  branch = data.refname origin
  session = data.sessionname origin
  if origin == data.MAIN then session = look.words (if runtime () then "home-runtime" else "home-main")
  if origin == data.STABLE then session = look.words "home-stable"
  trim digest
  ask Opening
}

fn close = {
  phase = Closed
  std.ui.letgo ()
  std.ui.again ()
}

fn sendone g ref std.gateway.Gateway -> bool = {
  use std.gateway
  let check = sha256 (encode draft)
  match phase {
    Reading => gateway.source g gateway.SourceSessions 0 session "" "" "" ""
    Opening => gateway.source g gateway.SourceOpen gateway.SOURCE_RESUME session branch "" "" ""
    Loading => gateway.sourceat g gateway.SourceShow (gateway.SOURCE_IF_SESSION | gateway.SOURCE_NAMESPACE) session branch namespace "" "" 0 check
    Saving => gateway.sourceat g gateway.SourceReplaceAll gateway.SOURCE_IF_SESSION session branch namespace "" document[0..length] 0 check
    Reviewing => gateway.sourceat g gateway.SourceDiff gateway.SOURCE_IF_SESSION session branch "" "" "" 0 check
    Committing => gateway.sourceat g gateway.SourceCommit gateway.SOURCE_IF_SESSION session branch "" "" "Edit source in Home" 0 check
    Building => gateway.sourceat g gateway.SourceBuild (gateway.SOURCE_RUNTIME | gateway.SOURCE_IF_ROOT) "" session "" "" "" 0 draft.root
    Starting => gateway.restart g target.program target.follows digest (u64 target.id) target.incarnation
    _ => false
  }
}

fn started id int, inc u64 = if phase == Starting then {
  newcell = id
  newinc = inc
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
  if result < 0 || phase != Starting && result != 0 then {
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
  } else if phase == Starting then {
    if newcell != result || newinc == 0 then {
      fail "Could not confirm which cell started."
      return
    }
    data.runcell = newcell
    data.runinc = newinc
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
      if data.inspectonly then {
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

fn edit = {
  use std.ui
  if pages > 1 then ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
    if page > 0 && look.button 811 "Previous" false && flush () then show (page - 1)
    var count = look.num "Part " (page + 1)
    data.add (ref count) (look.num " of " pages)
    ui.text count look.BLACK
    if page + 1 < pages && look.button 812 "Next" false && flush () then show (page + 1)
  }
  if wantkeys then {
    ui.grab ()
    wantkeys = false
  }
  let _ = ui.latin.field 813 (ref field) code { w = ui.FILL, h = look.max 80 (look.min 440 (ui.winh - 265)), pad = 12, color = look.PATH, radius = look.ROUND } look.BLACK "Enter G source" look.GREY (ui.latin.medium ()) { what gesture text =>
    if what == ui.edit.PASTE then clip.requestpaste gesture
    what != ui.edit.PASTE && clip.publish text
  }
  if noted != ui.edit.edits then trim message
}

fn choose = {
  use std.ui
  ui.text "Select one running cell" look.BLACK
  ui.para "Restart rebuilds its program at the listed revision and reopens its committed data. Other cells keep their runtime." source.PROSE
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
          ui.cut row.follows (if active then look.WHITE else source.PROSE) ui.End
          ui.text (look.num "Cell " row.id) (if active then look.WHITE else source.PROSE)
        }
      }
    }
    if count == 0 then ui.para "Run a named G program from Source first." source.PROSE
  }
}

-- Split large files near newlines between 16 and 32 KiB, leaving
-- room for edits. Long lines split at a UTF-8 boundary. The offsets
-- refer to the entire draft including edits on earlier pages.
global document arr std.gateway.NAMESPACE_MAX byte

global length int
global offsets arr 66 int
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
  var pos = 0
  loop {
    var end = length
    if end - pos > 32768 then {
      end = pos + 32768
      while end > pos + 16384 && document[end - 1] != 10 { end = end - 1 }
      if end == pos + 16384 then {
        end = pos + 32768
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
        newinc = 0
        ask Starting
      }
    }
  }
}

fn view = {
  use std.ui
  let idle = phase == Editing || phase == Choosing || phase == Failed || phase == Confirm
  if idle && !(phase == Editing && dirty ()) then for i in 0..ui.keyn {
    if ui.keyevents[i].logical == ui.KEY_ESC then {
      ui.used (i + 1)
      close ()
      return
    }
  }
  ui.press 754 { overlay = true, w = ui.FILL, across = ui.Center, along = ui.Center, color = 0x38CD000000000000 } {
    ui.box { w = look.min 800 ui.winw, maxh = ui.winh, scroll = true, pad = 20, gap = 12, color = look.WHITE, radius = look.CARDROUND } {
      ui.box { row = true, w = ui.FILL, across = ui.Center, gap = 8 } {
        ui.box { w = ui.FILL } {
          ui.cut (if namespace.len == 0 then "prelude" else namespace[0..namespace.len]) look.BLACK ui.Start
        }
        if digest.len > 0 then ui.text (look.short (look.sourcehash digest)) source.PROSE else ui.text session source.PROSE
      }
      if phase == Editing then edit () else if phase == Choosing then choose () else if phase == Confirm then {
        ui.text "Commit all saved changes in this draft?" look.BLACK
        look.kv "Branch" branch 60 source.PROSE
        if truncated then ui.text "Only the first changes are shown." source.PROSE
      } else if phase != Failed then {
        let status = match phase {
          Building => "Building runtime..."
          Starting => "Linking and restarting cell..."
          Saving => "Saving draft..."
          Committing => "Committing draft..."
          _ => "Reading source..."
        }
        ui.text status source.PROSE
      }
      if message.len > 0 then ui.para message look.BLACK
      if idle then actions ()
    }
  }
}
