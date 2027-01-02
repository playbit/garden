-- An Agent thread owns one working branch. Its number is append-only in
-- the store. A renamed thread keeps its visits, its replies and its draft.
global roots arr data.THREADS_MAX int

-- The Code subtree stays pinned to its first commit. History opens
-- later commits independently, so their definitions cannot mix.
fn ensure t int -> int = {
  let start = sources.nodes.len
  if roots[t] == 0 then {
    if start + 5 > sources.LIMIT then return 0
    let id = sources.key start
    roots[t] = id
    push sources.nodes sources.Node { parent = files.AGENT, kind = sources.Work, thread = t, first = start + 1, count = 4, state = data.Filled }
    for i in 0..4 {
      var n = sources.Node { parent = id, kind = (if i == 0 then sources.Chat else if i == 1 then sources.Changes else if i == 2 then sources.Code else sources.History), thread = t, state = data.Filled }
      data.add128 (ref n.name) (if i == 0 then "Agent" else if i == 1 then "Changes" else if i == 2 then "Code" else "History")
      if i == 2 then {
        n.root = sources.key sources.nodes.len
        n.state = data.Unasked
      }
      push sources.nodes n
    }
  }
  let root = sources.node roots[t]
  trim root.name
  data.add128 (ref root.name) data.threads[t].name
  roots[t]
}

fn outline pane ref files.Browser, selected int -> int = {
  var sel = selected
  for i in 2..data.threads.len {
    let t = data.threads.len + 1 - i
    if data.threads[t].state == data.Project then continue
    let root = ensure t
    if root != 0 then sel = sources.tree pane root sel
  }
  sel
}

fn here id int -> bool = {
  if !sources.dynamic id then return id == files.AGENT || id == files.NEW_CHAT
  let k = (sources.node id).kind
  k == sources.Work || k == sources.Chat || k == sources.Changes || k == sources.History
}

fn chat id int -> bool = id == files.NEW_CHAT || sources.dynamic id && (sources.node id).kind == sources.Chat || views.talk id

-- A project's branch has no thread, -1, until its first message.
fn thread id int -> int = if sources.dynamic id then (sources.node id).thread else if views.talk id then views.thread (views.node id).view else data.MAIN

fn closed t int -> bool = t >= 0 && data.concluded t

-- A composer belongs to its conversation. Until its first send a new
-- conversation belongs to the browser that started it. On a project's
-- branch the text belongs to that branch from the start.
type Draft = rec field std.ui.Field, text arr 512 byte, note buffer 128 byte

const DRAFTS int = data.THREADS_MAX + files.BROWSERS + views.LIMIT

global drafts arr DRAFTS Draft

fn composer pane ref files.Browser -> ref Draft = {
  if views.talk pane.place.id then return draft (views.node pane.place.id).view
  let t = thread pane.place.id
  ref drafts[if t == data.MAIN then data.THREADS_MAX + frame.FILES - pane.window else t]
}

fn paste text str, full bool = {
  let pane = files.bywindow (frame.front ())
  if !chat pane.place.id || closed (thread pane.place.id) then return
  let d = composer pane
  if !clip.asked (ref d.field) then return
  trim d.note
  if full || !std.ui.paste (ref d.field) d.text text then data.add128 (ref d.note) "The paste would exceed 512 bytes."
}

fn submit pane ref files.Browser = {
  use std.ui
  let t = thread pane.place.id
  let d = composer pane
  trim d.note
  if views.talk pane.place.id then {
    if !views.say (views.node pane.place.id).view d.text[0..d.field.len] then d.note = data.refusal else {
      let _ = ui.set (ref d.field) d.text ""
      (page pane).end = 0
      (page pane).parts = arr 6 int
    }
    ui.again ()
    return
  }
  if t == data.MAIN && sources.nodes.len + 5 > sources.LIMIT then {
    data.add128 (ref d.note) "Home reached its branch limit."
    return
  }
  let q = data.say t d.text[0..d.field.len] ""
  if q < 0 then d.note = data.refusal else {
    let _ = ui.set (ref d.field) d.text ""
    (page pane).end = 0
    (page pane).parts = arr 6 int
    if q != t then {
      let root = ensure q
      files.visit pane root (root - 1)
    }
  }
  ui.again ()
}

fn draft v int -> ref Draft = ref drafts[data.THREADS_MAX + files.BROWSERS + v]

-- A new branch's conversation begins with the words that it was made for.
-- Words that are not sent, or that cannot be kept, wait in the message box.
fn begin v int, text str, send bool = {
  let d = draft v
  trim d.note
  if send then {
    if views.say v text then return
    d.note = data.refusal
  }
  let _ = std.ui.set (ref d.field) d.text text
}

fn reply pane ref files.Browser = {
  use std.ui
  let t = thread pane.place.id
  let bound = views.talk pane.place.id
  let view = if bound then (views.node pane.place.id).view else 0
  let d = composer pane
  let active = frame.front () == pane.window
  let p = page pane
  let focused = active && p.keyed
  ui.box { w = ui.FILL, padx = 14, pady = 10, gap = 7, color = look.colors.chrome } {
    if bound && !views.granted view then ui.para (views.state view) look.colors.quiet else if closed t then ui.para (if data.threads[t].state == data.Landed then "Merged into main. This conversation is closed." else "Discarded branch. This conversation is closed.") look.colors.quiet else {
      if bound then agents.permits view
      ui.box { row = true, w = ui.FILL, across = ui.Center } {
        ui.cuttitle (if bound then "Message" else if t == data.MAIN then "Ask Agent" else "Reply to Agent") look.colors.text ui.Start
        if d.field.len > 0 then ui.label "Draft" look.colors.quiet 11 false
      }
      var sendnow = false
      ui.box { w = ui.FILL, pad = 3, color = look.colors.window, border = (if focused then 1.5 else 0.5), bordercolor = (if focused then look.colors.accent else look.colors.outline), radius = 4 } {
        if active then {
          if p.focus && !dialog () then {
            ui.grab ()
            p.focus = false
          }
          d.field.flags = ui.FIELD_MULTI | ui.FIELD_ENTER
          sendnow = ui.latin.field 1 (ref d.field) d.text { w = ui.FILL, minh = 48, maxh = 88, padx = 7, pady = 7 } look.colors.text (if bound then "Write about this branch..." else "Describe a change...") look.colors.quiet (ui.latin.medium ()) { what gesture text =>
            if what == ui.edit.PASTE then clip.sourcepaste gesture
            what != ui.edit.PASTE && clip.publish text
          }
          look.keepkeyed (ref p.keyed)
        } else ui.box { w = ui.FILL, h = 48, pad = 7, clip = true } {
          ui.para d.text[0..d.field.len] look.colors.text
        }
      }
      ui.box { row = true, w = ui.FILL, across = ui.Center, gap = 8 } {
        if d.note.len > 0 then ui.cuttitle d.note look.colors.text ui.Start else if bound then ui.cuttitle (agents.reader view) look.colors.quiet ui.Start else if data.agent.len == 0 then ui.cuttitle "No agent connected" look.colors.quiet ui.Start else ui.cuttitle data.agent look.colors.quiet ui.Start
        if d.field.len > 0 then {
          if (look.button 2 "Send" true || sendnow) && active then submit pane
        } else ui.label "Send" look.colors.quiet 12 true
      }
    }
  }
}

fn status t int -> str = {
  if data.threads[t].state == data.Landed then return "Merged"
  if data.threads[t].state == data.Discarded then return "Discarded"
  if data.activity[t].len > 0 then return "Working"
  if data.waiting t > 0 then return "Waiting"
  "Open"
}

-- Bound both wrapped text and font switches. A long reply remains
-- readable in parts even with three simultaneous conversations.
fn message pane ref files.Browser, slot int, m int, color u64 = {
  let text = data.text m
  let p = page pane
  var start = 0
  var part = 0
  loop {
    var end = start
    var breaks = 0
    while end < text.len && end - start < 1536 && breaks < 72 {
      let c = text[end]
      if c == 10 || c == 13 || c >= 192 then breaks = breaks + 1
      end = end + 1
    }
    while end < text.len && text[end] & 192 == 128 { end = end + 1 }
    if part >= p.parts[slot] || end == text.len then {
      std.ui.para text[start..end] color
      if start > 0 || end < text.len then std.ui.box { row = true, gap = 6 } {
        if start > 0 && look.button 55 "Previous Part" false then {
          p.parts[slot] = part - 1
          std.ui.again ()
        }
        if end < text.len && look.button 56 "Next Part" false then {
          p.parts[slot] = part + 1
          std.ui.again ()
        }
      }
      return
    }
    start = end
    part = part + 1
  }
}

fn conversation pane ref files.Browser, w int, t int = {
  use std.ui
  let p = page pane
  if t == data.MAIN then {
    ui.box { w = ui.FILL, h = ui.FILL, pad = 18, gap = 12, scroll = true } {
      files.heading "New conversation"
      ui.para "Your first message starts an Agent branch from main. Review its changes here before merging. Private trials stay separate." look.colors.text
      if data.agent.len == 0 then ui.para "Home will keep your message here until an agent connects." look.colors.quiet
    }
    return
  }
  let bound = views.talk pane.place.id
  if t < 0 then {
    ui.box { w = ui.FILL, h = ui.FILL, pad = 18, gap = 12, scroll = true } {
      ui.para "No messages yet. A conversation here stays with this branch when either is renamed." look.colors.quiet
      if bound then views.outcome pane (views.node pane.place.id).view
    }
    return
  }
  let opening = panel.startnote t
  let stop = if p.end == 0 then data.messages.len else p.end
  var first = stop
  var count = 0
  while first > 0 {
    if data.messages[first - 1].thread == t && first - 1 != opening then {
      if count == 6 then break
      count = count + 1
    }
    first = first - 1
  }
  ui.box { w = ui.FILL, h = ui.FILL, padx = 16, pady = 14, gap = 15, scroll = true, tail = true } {
    if first > 0 && look.button 12 "Earlier Messages" false then {
      p.parts = arr 6 int
      p.end = first
      ui.again ()
    }
    var slot = 0
    for m in first..stop {
      let msg = data.messages[m]
      if msg.thread != t || m == opening then continue
      ui.key m
      ui.box { w = ui.FILL, gap = 5 } {
        if msg.who == data.Note || msg.who == data.Stop then message pane slot m look.colors.quiet else if msg.who == data.Card then panel.card m (w - 32) else {
          ui.box { row = true, w = ui.FILL, across = ui.Center, gap = 7 } {
            look.icon (if msg.who == data.Person then ui.icons.Person else ui.icons.Bot) look.colors.text
            ui.cuttitle (if msg.who == data.Person then "You" else msg.author) look.colors.text ui.Start
          }
          message pane slot m look.colors.text
        }
      }
      slot = slot + 1
    }
    if p.end != 0 then {
      var next = stop
      var more = 0
      while next < data.messages.len && more < 6 {
        if data.messages[next].thread == t && next != opening then more = more + 1
        next = next + 1
      }
      if look.button 13 "Later Messages" false then {
        p.parts = arr 6 int
        p.end = if next == data.messages.len then 0 else next
        ui.again ()
      }
    } else {
      if if bound then agents.gate t == 0 else true then {
        if data.activity[t].len > 0 then {
          ui.para data.activity[t] look.colors.quiet
          if (bound || !llm.on) && look.button 59 "Stop" false then {
            data.stopagent t
            tests.leave t
            ui.again ()
          }
        } else if (bound || !data.concluded t) && data.waiting t > 0 then ui.para (if bound then if agents.missing (views.node pane.place.id).view then "Saved here. Its agent cannot answer." else "Saved here. Waiting for an agent." else if data.agent.len == 0 then "Saved here. Waiting for an agent to connect." else "Waiting for Agent...") look.colors.quiet
      }
      if bound then {
        ui.key 5000
        ui.box { w = ui.FILL, gap = 10 } { views.outcome pane (views.node pane.place.id).view }
      }
      if !bound && data.diffs[t] == data.Filled && data.changecount t > 0 then {
        let total = data.changecount t
        files.link pane (roots[t] - 2) "Review against main" (look.num "" total)
        if total == 1 && pane.place.id == roots[t] - 1 then {
          for c in 0..data.nchanges {
            if data.changes[c].thread == t && data.changekind c != data.Namespace then compare pane (w - 32) t c true
          }
        }
      }
    }
  }
}

-- Only the browser that asked for a comparison can display its two
-- answers. Changing selection or a Source notification retires the ticket.
type Body = rec state data.LoadState, text buffer 65536 byte

type Page = rec
  ticket int,
  focus bool,
  keyed bool,
  parts arr 6 int,
  end int,
  first int,
  name buffer 128 byte,
  before Body,
  after Body,
  partial bool

global pages arr files.BROWSERS Page
global serial int

fn page pane ref files.Browser -> ref Page = ref pages[frame.FILES - pane.window]

fn reset p ref Page = {
  serial = serial + 1
  p.ticket = serial
  p.before.state = data.Unasked
  p.after.state = data.Unasked
  p.partial = false
  p.first = 0
}

fn leave pane ref files.Browser = {
  let p = page pane
  reset p
  p.end = 0
  p.parts = arr 6 int
  trim p.name
}

fn invalidate pane ref files.Browser = {
  let t = thread pane.place.id
  if t > data.STABLE then data.rediff t else reset (page pane)
}

fn changed t int = {
  for i in 0..files.BROWSERS {
    let pane = ref files.windows[i]
    if pane.window != 0 && thread pane.place.id == t then reset (ref pages[i])
  }
}

fn received a real.Ask, result int, text str = {
  for i in 0..files.BROWSERS {
    let p = ref pages[i]
    if p.ticket != a.cell then continue
    p.partial = real.cut
    if a.kind == real.AskAfter then fill (ref p.after) result text false else fill (ref p.before) result text (a.kind == real.AskHistory)
  }
}

fn fill b ref Body, result int, text str, log bool = {
  if b.state != data.Asked then return
  if result != 0 || real.cut && !log then {
    b.state = data.Refused
    return
  }
  trim b.text
  for c in text { push b.text c }
  b.state = data.Filled
}

-- A history visit has no edit target, even at a named ref's tip.
fn opencommit pane ref files.Browser, hash str = {
  for i in 0..sources.nodes.len {
    let n = ref sources.nodes[i]
    if n.kind == sources.Branch && data.same n.tag hash && sources.latest n == 0 then {
      let root = sources.key i
      files.visit pane root root
      files.expand pane root
      return
    }
  }
  if sources.nodes.len >= sources.LIMIT then return
  let root = sources.key sources.nodes.len
  var n = sources.Node { parent = files.REFS, root = root, kind = sources.Branch, tag = look.words hash }
  data.add128 (ref n.name) (look.short (look.sourcehash hash))
  push sources.nodes n
  files.visit pane root root
  files.expand pane root
}

fn history pane ref files.Browser, where str = {
  use std.ui
  let p = page pane
  if p.before.state == data.Unasked && real.offer real.AskHistory p.ticket "" where "" then p.before.state = data.Asked
  ui.box { w = ui.FILL, h = ui.FILL, pad = 14, gap = 6, scroll = true } {
    if p.before.state != data.Filled then {
      ui.para (if p.before.state == data.Refused then "Could not read history. Refresh to try again." else "Reading commits...") look.colors.quiet
      return
    }
    files.heading "Branch history"
    let text = p.before.text[0..p.before.text.len]
    var s = 0
    var row = 0
    while s < text.len && row < p.first + 14 {
      let end = real.lineend text s
      if end == text.len then break
      let line = text[s..end]
      s = end + 1
      if line.len < 67 || line[64] != 32 || !look.ishex line[0..64] then continue
      let location = real.wordend line 65
      if location == line.len then continue
      row = row + 1
      if row <= p.first then continue
      let hash = line[0..64]
      let date = line[65..location]
      let message = line[location + 1..line.len]
      let hit = ui.press (1000 + row) { row = true, w = ui.FILL, h = 53, padx = 8, gap = 9, across = ui.Center, radius = 4, hover = look.colors.hover } {
        look.icon ui.icons.Branch look.colors.text
        ui.box { w = ui.FILL, gap = 4 } {
          ui.cuttitle (if message.len > 0 then message else "Commit") look.colors.text ui.Start
          ui.label (if date.len == 20 then date[0..10] else date) look.colors.quiet 11 false
        }
        ui.label (look.short (look.sourcehash hash)) look.colors.quiet 11 false
        look.icon ui.icons.ChevronRight look.colors.text
      }
      if hit.clicked then {
        opencommit pane hash
        return
      }
    }
    let t = thread pane.place.id
    if t > data.STABLE then {
      files.rule ()
      ui.title "Related work" look.colors.text
      files.link pane (roots[t] - 1) data.threads[t].name (look.num2 (data.count t) " messages")
    }
    if row == 0 then ui.para "No commits yet." look.colors.quiet
    if p.partial then ui.para "For earlier records, open the oldest commit shown and select History." look.colors.quiet
    if sources.nodes.len == sources.LIMIT then ui.para "Home reached its source browser limit." look.colors.quiet
    ui.box { row = true, gap = 8 } {
      if p.first > 0 && look.button 14 "Newer" false then {
        p.first = p.first - 14
        ui.again ()
      }
      if s < text.len && row == p.first + 14 && look.button 15 "Older" false then {
        p.first = p.first + 14
        ui.again ()
      }
    }
  }
}

fn compare pane ref files.Browser, w int, t int, c int, preview bool = {
  use std.ui
  let p = page pane
  let item = data.changes[c]
  let location = data.readat t
  if item.new then {
    trim p.before.text
    p.before.state = data.Filled
  } else if p.before.state == data.Unasked && real.offer real.AskBefore p.ticket item.name "main" "" then p.before.state = data.Asked
  if item.gone then {
    trim p.after.text
    p.after.state = data.Filled
  } else if p.after.state == data.Unasked && real.offer real.AskAfter p.ticket item.name location "" then p.after.state = data.Asked
  let limit = if preview then 4 else 12
  ui.box { w = ui.FILL, h = (if preview then 0 else ui.FILL), pad = (if preview then 0 else 14), gap = 8, scroll = !preview } {
    ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
      ui.cuttitle item.name look.colors.text ui.Start
      if !preview && !item.gone && !data.concluded t && look.button 19 "Edit Draft..." false then branch.begin pane branch.Edit t item.name
    }
    if p.before.state == data.Refused || p.after.state == data.Refused then {
      ui.para "Could not read the complete definition. Refresh to try again." look.colors.quiet
    } else if p.before.state != data.Filled || p.after.state != data.Filled then ui.text "Reading changes..." look.colors.quiet else {
      let a = p.before.text[0..p.before.text.len]
      let b = p.after.text[0..p.after.text.len]
      var common = 0
      var i = 0
      while i < a.len && i < b.len && a[i] == b[i] {
        if a[i] == 10 then common = i + 1
        i = i + 1
      }
      var tail = 0
      var j = 0
      while j < a.len - common && j < b.len - common && a[a.len - j - 1] == b[b.len - j - 1] {
        if a[a.len - j - 1] == 10 then tail = j
        j = j + 1
      }
      var more = false
      if a.len > common + tail then {
        ui.title "−   main" look.colors.text
        more = revision.snippet a[common..a.len - tail] p.first limit (w - 28) look.colors.removed
      }
      if b.len > common + tail then {
        ui.title "+   Branch" look.colors.text
        if revision.snippet b[common..b.len - tail] p.first limit (w - 28) look.colors.added then more = true
      }
      if data.same a b then ui.para "The definition text matches main." look.colors.quiet
      if preview && more then ui.label "Open Changes for the full comparison." look.colors.quiet 11 false
      if !preview then ui.box { row = true, gap = 8 } {
        if p.first > 0 && look.button 17 "Previous" false then {
          p.first = p.first - 12
          ui.again ()
        }
        if more && look.button 18 "Next" false then {
          p.first = p.first + 12
          ui.again ()
        }
      }
    }
  }
}

fn changes pane ref files.Browser, w int, t int = {
  use std.ui
  let p = page pane
  if data.diffs[t] != data.Filled then {
    ui.box { w = ui.FILL, h = ui.FILL, pad = 16 } {
      ui.para (if data.diffs[t] == data.Refused then "Could not compare with main. Refresh to try again." else "Comparing with main...") look.colors.quiet
    }
    return
  }
  var rows = buffer data.CHANGES_MAX int
  for c in 0..data.nchanges {
    if data.changes[c].thread != t then continue
    if data.same p.name data.changes[c].name then return compare pane w t c false
    push rows c
  }
  trim p.name
  if rows.len == 0 then {
    ui.box { w = ui.FILL, h = ui.FILL, pad = 16 } {
      ui.para "No changes from main." look.colors.quiet
    }
    return
  }
  ui.list 25 { w = ui.FILL, h = ui.FILL, maxh = pane.height, padx = 8, pady = 6 } rows.len (2 * files.rowheight pane.height) { i =>
    let c = rows[i]
    let item = data.changes[c]
    let space = data.changekind c == data.Namespace
    let hit = ui.press (1000 + i) { row = true, w = ui.FILL, h = 52, padx = 8, gap = 9, across = ui.Center, radius = 4, hover = look.colors.hover } {
      look.icon (if space then ui.icons.Folder else ui.icons.Binary) look.colors.text
      ui.box { w = ui.FILL, gap = 3 } {
        ui.cuttitle item.name look.colors.text ui.Start
        ui.label (if space then "Namespace changed" else if item.new then "Added" else if item.gone then "Removed" else "Modified") look.colors.quiet 11 false
      }
      if !space then look.icon ui.icons.ChevronRight look.colors.text
    }
    if hit.clicked && !space then {
      reset p
      p.name = item.name
      ui.again ()
    }
  }
}

fn view pane ref files.Browser, w int = {
  use std.ui
  let id = pane.place.id
  if id == files.AGENT then {
    var branches = 0
    for i in 2..data.threads.len {
      if data.threads[i].state != data.Project then branches = branches + 1
    }
    if branches == 0 then {
      ui.box { w = ui.FILL, h = ui.FILL, pad = 16, gap = 12, scroll = true } {
        files.heading "Work with Agent"
        ui.para "Start a conversation to work on a branch of Garden. Each branch keeps its conversation, changes and commit history together." look.colors.text
      }
    } else ui.list 27 { w = ui.FILL, h = ui.FILL, maxh = pane.height, padx = 8, pady = 6 } branches (2 * files.rowheight pane.height) { i =>
      var t = data.threads.len
      var left = i + 1
      while left > 0 {
        t = t - 1
        if data.threads[t].state != data.Project then left = left - 1
      }
      let root = ensure t
      if root == 0 then ui.text "Branch limit reached" look.colors.quiet else files.link pane root (data.refname t) (status t)
    }
    return
  }
  if id == files.NEW_CHAT then return conversation pane w data.MAIN
  let n = sources.node id
  if n.root != 0 then return history pane (sources.node n.root).tag
  let t = n.thread
  let root = ensure t
  if n.kind != sources.History then data.wantchanges t
  ui.box { row = true, w = ui.FILL, padx = 16, h = 52, color = look.colors.well, gap = 8, across = ui.Center } {
    look.icon ui.icons.Branch look.colors.text
    ui.box { w = ui.FILL, gap = 2 } {
      ui.cuttitle data.threads[t].name look.colors.text ui.Start
      ui.label (data.refname t) look.colors.quiet 11 false
    }
    ui.label (status t) look.colors.quiet 11 false
  }
  files.rule ()
  if n.kind == sources.Work then {
    ui.box { w = ui.FILL, h = ui.FILL, pad = 14, gap = 9, scroll = true } {
      ui.title (data.refname t) look.colors.text
      if data.threads[t].summary.len > 0 then ui.para data.threads[t].summary look.colors.quiet
      files.link pane (root - 1) "Conversation" ""
      files.link pane (root - 2) "Compare with main" ""
      files.link pane (root - 3) "Committed snapshot" ""
      files.link pane (root - 4) "Browse all commits" ""
    }
  } else if n.kind == sources.Chat then conversation pane w t else if n.kind == sources.Changes then changes pane w t else history pane (data.refname t)
}

fn footer pane ref files.Browser = {
  use std.ui
  let id = pane.place.id
  if chat id then return reply pane
  let t = thread id
  let p = page pane
  ui.box { w = ui.FILL, row = true, h = 48, padx = 12, gap = 8, across = ui.Center } {
    if id == files.AGENT then {
      if look.button 35 "New Branch..." false then branch.begin pane branch.New 0 ""
      ui.rect { w = ui.FILL }
      if look.button 36 "New Conversation..." true then files.reveal pane files.NEW_CHAT
    } else if t == data.MAIN then {
      ui.label "Select a commit to browse its code." look.colors.quiet 11 false
    } else {
      if p.name.len > 0 then {
        if look.button 31 "All Changes" false then {
          leave pane
          ui.again ()
        }
      } else if (sources.node id).kind == sources.History || data.concluded t then {
        if look.button 32 "Open in New Window" false then files.separate pane
      } else if look.button 33 "Agent" false then files.reveal pane (roots[t] - 1)
      ui.rect { w = ui.FILL }
      if (sources.node id).kind == sources.History || data.concluded t then {
        if look.button 34 "Agent" false then files.reveal pane (roots[t] - 1)
      } else branch.actions pane t
    }
  }
}
