-- Visits hold a stable node ID. A moved ref gets a new root, so Back,
-- other windows and outstanding reads keep their original commit.
const LIMIT int = 32768

-- Gateway paths allow 591 bytes including dots.
const PARTS int = 296

-- Source can resolve a named ref but has no operation to enumerate refs.
const REFS int = 3

type Tip = rec id int, state data.LoadState, dirty bool

global tips arr REFS Tip

type Kind = enum#u32 Branch#0 | Namespace#1 | Definition#2 | Draft#3 | Binary#4 | Work#5 | Chat#6 | Changes#7 | History#8 | Code#9

type Node = rec
  parent int,
  root int,
  kind Kind,
  thread int,
  name buffer 128 byte,
  tag buffer 64 byte,
  state data.LoadState,
  first int,
  count int

global nodes buffer LIMIT Node

fn dynamic id int -> bool = id < -files.BUILTINS && id >= -files.BUILTINS - LIMIT
fn index id int -> int = -id - files.BUILTINS - 1
fn key i int -> int = -files.BUILTINS - 1 - i
fn node id int -> ref Node = ref nodes[index id]
fn tipname i int -> str = if i == 0 then "main" else if i == 1 then "stable" else "upstream"

fn latest root ref Node -> int = {
  for tip in tips { if tip.id != 0 && data.same (node tip.id).name root.name then return tip.id }
  0
}

fn heads = {
  for i in 0..REFS {
    if tips[i].state == data.Unasked && real.offer real.AskRef i "" (tipname i) "" then tips[i].state = data.Asked
  }
}

-- HEAD also returns a session's base. Only publish a named ref when
-- Source confirms that this name does not belong to a session.
fn head i int, result int, text str = {
  if result == 0 && !real.cut && text.len == 65 && text[64] == 10 && look.ishex text[0..64] then {
    if real.offer real.AskRefName i "" (tipname i) text[0..64] then return
  }
  tips[i].state = data.Refused
}

fn checked i int, result int, pin buffer 64 byte = {
  let tip = ref tips[i]
  tip.state = data.Refused
  if result != std.gateway.SOURCE_CHANGED then return
  if tip.id != 0 && data.same (node tip.id).tag pin then {
    tip.state = data.Filled
    return
  }
  if nodes.len == LIMIT then return
  tip.id = key nodes.len
  var root = Node { parent = files.REFS, root = tip.id, kind = Branch, tag = pin }
  data.add128 (ref root.name) (tipname i)
  push nodes root
  tip.state = data.Filled
}

fn path id int -> buffer 592 byte = {
  var result = buffer 592 byte
  var parts = buffer PARTS int
  var n = id
  while n != (node id).root {
    if parts.len == PARTS then return result
    push parts n
    n = (node n).parent
  }
  for i in 0..parts.len {
    let name = (node parts[parts.len - 1 - i]).name
    if result.len + name.len + 1 > 592 then {
      trim result
      return result
    }
    if i > 0 then push result 46
    for c in name { push result c }
  }
  result
}

fn read id int = {
  let n = node id
  if n.state != data.Unasked || n.kind == Definition || n.kind == Binary then return
  if n.kind == Code && n.tag.len == 0 then {
    if real.offer real.AskSnapshot id "" (data.refname n.thread) "" then n.state = data.Asked
    return
  }
  if n.kind == Namespace && (path id).len == 0 then {
    n.state = data.Refused
    return
  }
  if real.offer real.AskTree id "" (node n.root).tag "" then n.state = data.Asked
}

-- A graph listing includes a hash and signature for every definition.
-- Keep room for large namespaces without widening unrelated replies.
const LIST_BYTES int = 1048576

global listing buffer LIST_BYTES byte

-- Children of one LIST occupy a contiguous range. The same names
-- under two commits never share a cache entry.
-- A namespace keeps its direct window entry's source hash from
-- this LIST. A later change to the ref must not redirect Run.
fn listed id int, result int, text str = {
  let n = node id
  n.state = data.Refused
  if result != 0 || real.cut then return
  let first = nodes.len
  if n.kind == Branch && first < LIMIT then {
    var history = Node { parent = id, root = id, kind = History, state = data.Filled }
    data.add128 (ref history.name) "History"
    push nodes history
  }
  for pass in 0..2 {
    var s = 0
    while s < text.len {
      let end = real.lineend text s
      let line = text[s..end]
      s = end + 1
      var child = Node { parent = id, root = n.root }
      if pass == 0 && (real.starts line "namespace " || real.starts line "binary ") then {
        let binary = real.starts line "binary "
        let start = if binary then 7 else 10
        let rest = line[start..line.len]
        let name = source.last rest[0..real.sentence rest]
        if name.len == 0 || name.len > 128 then continue
        child.kind = if binary then Binary else Namespace
        if binary then child.tag = look.words "Binary"
        data.add128 (ref child.name) name
      } else if pass == 1 && line.len > 66 && line[64] == 32 && look.ishex line[0..64] then {
        var start = 65
        if real.starts line[start..line.len] "scrub " then start = start + 6
        if real.starts line[start..line.len] "raw " then start = start + 4
        let pos = real.wordend line start
        if pos + 1 >= line.len then continue
        let name = line[pos + 1..real.wordend line (pos + 1)]
        if name.len == 0 || name.len > 128 then continue
        child.kind = Definition
        child.tag = look.words line[start..pos]
        data.add128 (ref child.name) name
        if n.kind == Namespace && data.same child.tag "fn" && data.same name "main" then {
          let signature = line[0..real.sentence line]
          let arg = real.wordend signature (pos + 6)
          if arg < signature.len && data.same signature[arg..signature.len] " std.start.Grants" then n.tag = look.words line[0..64]
        }
      } else continue
      if nodes.len == LIMIT then { return }
      push nodes child
    }
  }
  n.first = first
  n.count = nodes.len - first
  n.state = data.Filled
}

fn tree pane ref files.Browser, root int, selected int -> int = {
  var cursor = root
  var sel = selected
  loop {
    if cursor == pane.place.id then sel = files.outline.len
    push files.outline cursor
    if files.expanded pane cursor then {
      read cursor
      if (node cursor).count > 0 then {
        cursor = key (node cursor).first
        continue
      }
    }
    while cursor != root {
      let parent = (node cursor).parent
      if index cursor + 1 < (node parent).first + (node parent).count then break
      cursor = parent
    }
    if cursor == root then return sel
    cursor = cursor - 1
  }
}

-- Source sessions have no commit of their own. Keep their identity
-- independent of the order in which Source returns them on refresh.
global branches buffer 16 int

fn sessions = {
  trim branches
  for branch in programs.branches {
    var id = 0
    for i in 0..nodes.len {
      if nodes[i].kind == Draft && data.same nodes[i].tag branch then {
        id = key i
        break
      }
    }
    if id == 0 && nodes.len < LIMIT then {
      id = key nodes.len
      var n = Node { parent = files.DRAFTS, kind = Draft, tag = branch }
      data.add128 (ref n.name) (programs.pretty branch)
      push nodes n
    }
    if id != 0 then push branches id
  }
}

fn drafts pane ref files.Browser, selected int -> int = {
  programs.load ()
  var sel = selected
  for id in branches {
    if id == pane.place.id then sel = files.outline.len
    push files.outline id
  }
  sel
}

fn outline pane ref files.Browser, selected int -> int = {
  heads ()
  var sel = selected
  var old = 0
  if dynamic pane.place.id then old = (node pane.place.id).root
  for tip in tips {
    if tip.id == 0 then continue
    if tip.id == old then old = 0
    sel = tree pane tip.id sel
  }
  if old != 0 && (node old).parent == files.REFS then sel = tree pane old sel
  sel
}

fn here id int -> bool = id <= files.SOURCES && id >= files.NEW_CHAT || dynamic id

type Preview = rec
  id int,
  state data.LoadState,
  code buffer 65536 byte,
  first int

global previews arr files.BROWSERS Preview

-- Only committed definitions use this ring. A node belongs to a single
-- immutable snapshot, even when its branch moves or a draft changes.
-- Longer definitions still have the full per-window reply buffer.
type Recent = rec id int, code buffer 8192 byte

global recent arr 24 Recent
global next int

fn cached id int -> int = {
  for i in 0..recent.len { if recent[i].id == id then return i }
  -1
}

-- Use the interval between press and release for the read. A cancelled
-- press can warm the cache, but cannot change selection or pagination.
fn press id int = {
  if !dynamic id || (node id).kind != Definition || cached id >= 0 || real.nasks != 0 then return
  if (path id).len > 0 then { let _ = real.offer real.AskBody id "" (node (node id).root).tag "" }
}

fn fill p ref Preview, text str = {
  trim p.code
  for c in text { push p.code c }
  p.first = 0
  p.state = data.Filled
}

fn preview p ref Preview, id int = {
  if p.id != id then {
    p.id = id
    p.state = data.Unasked
    let i = cached id
    if i >= 0 then fill p recent[i].code
  }
  if p.state == data.Unasked && real.offer real.AskBody id "" (node (node id).root).tag "" then p.state = data.Asked
}

fn received id int, result int, text str = {
  if result == 0 && !real.cut && text.len <= 8192 && cached id < 0 then {
    let slot = ref recent[next]
    slot.id = id
    trim slot.code
    for c in text { push slot.code c }
    next = (next + 1) % recent.len
  }
  for i in 0..files.BROWSERS {
    let p = ref previews[i]
    if p.id != id || p.state != data.Asked then continue
    p.state = data.Refused
    if result == 0 && !real.cut && text.len <= 65536 then fill p text
  }
}

-- Source notifications retire an editable tip, never a browser visit.
-- The next listing can expose a new tip beside the pinned selection.
-- Drain the outstanding reply before asking again. HEAD and the
-- session check must describe the same use of this name.
fn changed where str = {
  for i in 0..REFS {
    if where.len > 0 && !data.same where (tipname i) then continue
    let tip = ref tips[i]
    if tip.state == data.Asked then tip.dirty = true else tip.state = data.Unasked
  }
}

fn refresh pane ref files.Browser = {
  work.invalidate pane
  programs.refresh ()
  for i in 0..REFS { if tips[i].state != data.Asked then tips[i].state = data.Unasked }
  let id = pane.place.id
  if dynamic id then {
    let n = node id
    if n.state == data.Refused then n.state = data.Unasked
    let i = cached id
    if i >= 0 then recent[i].id = 0
    previews[frame.FILES - pane.window].id = 0
  }
  heads ()
}

fn overview pane ref files.Browser = {
  use std.ui
  let id = pane.place.id
  heads ()
  programs.load ()
  ui.box { w = ui.FILL, h = ui.FILL, scroll = true, pad = 16, gap = 12 } {
    if id == files.SOURCES then {
      files.heading "Projects"
      files.link pane files.PROJECT "Original project" "Local"
      files.rule ()
      files.link pane files.DRAFTS "Local edits and trials" ""
      files.link pane files.AGENT "Conversations, changes and history" ""
      programs.copies false
      if finder.pins.len > 0 then {
        files.rule ()
        ui.title "Saved revisions" look.colors.text
        for i in 0..finder.pins.len {
          let pin = finder.pins[i]
          if finder.row pin false true (2000 + i) then revision.show pin.hash 0
        }
      }
    } else if id == files.DRAFTS then {
      files.heading "My private branches"
      programs.copies false
    } else {
      if id == files.PROJECT then {
        files.heading "Original project"
        files.link pane files.REFS "Browse committed code" ""
        files.rule ()
      }
      ui.title "Project refs" look.colors.text
      var loading = false
      for tip in tips {
        if tip.state == data.Asked || tip.state == data.Unasked then loading = true
        if tip.id == 0 then continue
        let hash = std.base58.encode (look.unhex (node tip.id).tag)
        files.link pane tip.id hash (if tip.state == data.Refused then "Last seen" else if editable tip.id >= 0 then "Current" else "Read only")
      }
      if loading then ui.text "Checking refs..." look.colors.quiet else if tips[0].state == data.Refused then ui.para "Could not read main. Choose Refresh to check again." look.colors.quiet
      if id == files.PROJECT && data.landed.len > 0 then {
        files.rule ()
        ui.title "Merged into main" look.colors.text
        for i in 0..data.landed.len {
          let t = data.landed[data.landed.len - i - 1]
          if t <= data.STABLE || t >= data.threads.len then continue
          let root = work.ensure t
          if root != 0 then files.link pane root data.threads[t].summary data.shown[t].time
        }
      }
    }
  }
}

fn view pane ref files.Browser, w int = {
  use std.ui
  let id = pane.place.id
  if work.here id then return work.view pane w
  if !dynamic id then return overview pane
  let n = node id
  if n.kind == Draft then {
    let i = programs.origin n.tag
    ui.box { w = ui.FILL, h = ui.FILL, pad = 16, gap = 12, scroll = true } {
      files.heading "Private branch"
      ui.title n.name look.colors.text
      if i >= 0 then {
        let item = ref programs.origins[i]
        ui.para item.entry look.colors.text
        files.rule ()
        ui.title "Original revision" look.colors.text
        ui.para (std.base58.encode item.pin) look.colors.quiet
        if look.button 81 "Show Base" false then revision.show item.pin 0
      }
      ui.para "Opening the branch returns to its own window and keeps any pending edits." look.colors.quiet
    }
    return
  }
  let root = node n.root
  if root.kind == Branch then heads ()
  if root.kind == Code && root.tag.len == 0 then {
    read id
    ui.box { w = ui.FILL, h = ui.FILL, pad = 16 } {
      ui.para (if root.state == data.Refused then "No committed code available. Refresh after the branch is ready." else "Resolving branch...") look.colors.quiet
    }
    return
  }
  let hash = std.base58.encode (look.unhex root.tag)
  let name = path id
  ui.box { row = true, w = ui.FILL, padx = 16, h = 42, gap = 8, across = ui.Center } {
    look.icon ui.icons.Branch look.colors.text
    ui.cuttitle root.name look.colors.text ui.Start
    ui.label (look.short hash) look.colors.quiet 11 false
    let current = latest root
    if root.kind == Code then {
      ui.label "Snapshot" look.colors.quiet 11 false
      if look.button 80 "History" false then files.reveal pane (work.roots[root.thread] - 4)
    } else if current != 0 && current != n.root then {
      if look.button 80 "Show Latest" false then files.reveal pane current
    } else if editable n.root >= 0 then {
      if n.kind != Branch && root.count > 0 && look.button 80 "History" false then files.reveal pane (key root.first)
    } else ui.label "Read only" look.colors.quiet 11 false
  }
  files.rule ()
  let program = finder.page pane.window
  let space = runnable id
  if space != 0 && root.kind == Code then running space w
  if program.message.len > 0 && space != 0 then ui.box { w = ui.FILL, pad = 12 } {
    ui.para program.message look.colors.text
  }
  if n.kind == Binary then {
    ui.box { w = ui.FILL, h = ui.FILL, pad = 16, gap = 12, scroll = true } {
      ui.title "Binary" look.colors.text
      ui.para name look.colors.text
      ui.para "This entry contains compiled code. G definitions are unavailable." look.colors.quiet
    }
  } else if n.kind == Definition then {
    let p = ref previews[frame.FILES - pane.window]
    if name.len == 0 then {
      p.id = id
      p.state = data.Refused
    } else preview p id
    ui.box { w = ui.FILL, h = ui.FILL, pad = 16, gap = 12, scroll = true } {
      ui.para name look.colors.text
      if p.state == data.Refused then ui.para "Could not read this definition. Choose Refresh to retry." look.colors.quiet else if p.state != data.Filled then ui.text "Reading definition..." look.colors.quiet else {
        let more = revision.lines p.code p.first 24 (w - 32)
        ui.box { row = true, gap = 6 } {
          if p.first > 0 && look.button 73 "Previous" false then {
            p.first = p.first - 24
            ui.again ()
          }
          if more && look.button 74 "Next" false then {
            p.first = p.first + 24
            ui.again ()
          }
        }
        files.rule ()
        ui.title "Commit" look.colors.text
        ui.para hash look.colors.quiet
      }
    }
  } else {
    read id
    if n.count > 0 then ui.list 72 { w = ui.FILL, h = ui.FILL, padx = 8, pady = 6, maxh = pane.height } n.count (2 * files.rowheight pane.height) { i =>
      let child = key (n.first + i)
      let item = node child
      files.link pane child (if item.kind == Namespace then "Namespace" else item.tag) ""
    } else ui.box { w = ui.FILL, h = ui.FILL, pad = 16 } {
      if nodes.len == LIMIT then ui.para "Home reached its source browser limit." look.colors.quiet else if n.state == data.Refused then ui.para "Could not list this namespace. Choose Refresh to retry." look.colors.quiet else if n.state == data.Filled then ui.text "Empty namespace" look.colors.quiet else ui.text "Reading source..." look.colors.quiet
    }
  }
}

-- Use the rightmost preview of this entry. Its program stays pinned
-- even if the branch changes again.
fn running space int, w int = {
  for i in 0..frame.count {
    use std.ui
    let id = frame.stack[frame.count - i - 1].id
    if !frame.isapp id then continue
    let app = ref launch.windows[frame.APP - id]
    if app.space != space || app.scene == 0 then continue
    ui.box { w = ui.FILL, row = true, h = 40, padx = 16, gap = 8, across = ui.Center } {
      look.icon ui.icons.Window look.colors.text
      ui.cuttitle "Running draft" look.colors.text ui.Start
      if w >= 380 then ui.label (look.short (std.base58.encode app.hash)) look.colors.quiet 11 false
      if w >= 300 && look.button 82 "Show Window" false then frame.open id
      if look.button 83 "Show Source" false then revision.inspect app.hash 0 app.space
    }
    files.rule ()
    return
  }
}

-- Raise the branch without resetting its selection, draft or history.
-- The original browser may have moved on since the program started.
fn returnto space int = {
  let root = (node (node space).root).parent
  var program = frame.NONE
  var fallback = frame.NONE
  for i in 0..frame.count {
    let id = frame.stack[frame.count - 1 - i].id
    if !frame.isbrowser id then continue
    let selected = (files.bywindow id).place.id
    if files.depth selected root < 0 then continue
    let p = branch.page id
    if p.step == branch.Editing || p.step == branch.Save then return frame.open id
    if program == frame.NONE && runnable selected == space then program = id
    if fallback == frame.NONE then fallback = id
  }
  if program != frame.NONE then return frame.open program
  if fallback != frame.NONE then return frame.open fallback
  let slot = files.freewindow ()
  if slot < 0 then {
    trim revision.warning
    data.add128 (ref revision.warning) "Close a browser window to return to this branch."
    return
  }
  let id = frame.FILES - slot
  files.windows[slot] = files.Browser { window = id }
  files.showplace (files.bywindow id) { root = root, id = space }
  frame.open id
}

-- A branch definition can run its namespace's draft. Other snapshots
-- offer Run Snapshot only on the namespace and its main function.
fn runnable id int -> int = {
  if !dynamic id then return 0
  let item = node id
  var owner = id
  if item.kind == Definition && (data.same item.name "main" || (node item.root).kind == Code) then owner = item.parent
  let ns = node owner
  if ns.kind == Namespace && ns.state == data.Filled && ns.tag.len == 64 then owner else 0
}

-- Browsing a revision doesn't confer an edit target. Only the live
-- project refs open named drafts. Other commits remain read-only.
fn editable id int -> int = {
  if !dynamic id then return -1
  let n = node id
  if n.kind != Namespace && n.kind != Definition && n.kind != Branch then return -1
  for i in 0..2 {
    if tips[i].state == data.Filled && tips[i].id != 0 && tips[i].id == n.root then return i
  }
  -1
}

fn editref id int, t int = {
  let n = node id
  let owner = if n.kind == Definition then n.parent else id
  let name = path owner
  if name.len == 0 && owner != n.root then return
  if look.button 54 (if name.len == 0 then "Edit prelude..." else if data.same name "sys.runtime" then "Edit runtime..." else "Edit namespace...") false then {
    editor.open (-1) name t
    editor.expected = (node n.root).tag
  }
}

fn footer pane ref files.Browser, w int = {
  use std.ui
  if work.here pane.place.id then return work.footer pane
  let id = pane.place.id
  ui.box { w = ui.FILL, row = true, h = 48, padx = 12, gap = 8, across = ui.Center } {
    let t = editable id
    if t >= 0 then editref id t
    let entry = runnable id
    if entry != 0 then {
      let window = pane.window
      let root = node (node entry).root
      let draft = root.kind == Code && !data.concluded root.thread
      let definition = id != entry
      let snapshot = !definition || data.same (node id).name "main"
      if root.kind == Code then {
        if w >= (if draft && snapshot && definition then 390 else 320) && look.button 56 "Changes" false then files.reveal pane (work.roots[root.thread] - 2)
      } else if w >= (if t >= 0 then 463 else 337) && look.button 52 "Open in New Window" false then files.separate pane
      ui.rect { w = ui.FILL }
      if sharing.receiving () then sharing.progress () else if launch.owner != 0 then {
        ui.cut (if launch.pending != 0 then "Preparing draft..." else "Preparing...") look.colors.quiet ui.End
        if look.button 57 "Cancel" false then launch.cancel ()
      } else {
        if draft && definition && look.button 55 "Edit Draft..." (!snapshot) then branch.begin pane branch.Edit root.thread (path id)
        if snapshot && (!draft || !definition || w >= 285) && look.button 58 "Run Snapshot" true then {
          finder.note window ""
          finder.prepare window sharing.Window (look.unhex (node entry).tag)
        }
        if draft && look.button 59 "Run Draft" false then sharing.rundraft window entry ""
      }
      return
    }
    if dynamic id && (node id).root != 0 && (node (node id).root).kind == Code then {
      let thread = (node (node id).root).thread
      if look.button 56 "Changes" false then files.reveal pane (work.roots[thread] - 2)
      ui.rect { w = ui.FILL }
      if (node id).kind == Definition && !data.concluded thread then {
        if look.button 55 "Edit Draft..." true then branch.begin pane branch.Edit thread (path id)
      } else if look.button 52 "Open in New Window" false then files.separate pane
      return
    }
    if t >= 0 then {
      ui.rect { w = ui.FILL }
      if (node id).kind == Branch && tips[0].state == data.Filled then {
        if look.button 53 (if t == data.MAIN then "Review Promotion..." else "Compare with main...") true then branch.begin pane branch.Promote data.STABLE (node tips[0].id).tag
      } else if w >= 330 && look.button 52 "Open in New Window" false then files.separate pane
      return
    }
    if id == files.SOURCES && look.button 50 "Project Tools..." false then frame.open frame.HOME
    ui.rect { w = ui.FILL }
    if id == files.SOURCES then {
      if look.button 51 "Browse Refs" true then files.reveal pane files.REFS
    } else if dynamic id && (node id).kind == Draft then {
      if look.button 51 "Open Branch" true then revision.reopen (node id).tag
    } else if look.button 52 "Open in New Window" true then files.separate pane
  }
}
