-- Work in progress at the top of My Garden, so that a person goes on where
-- they or an agent stopped. A row is a branch of a project. What needs a
-- decision comes first, then the branch that was spoken in last. Nothing is
-- stored for it. The rows come from the conversations, the requests and the
-- reviews that Home keeps.

const MOST int = 5

type Need = enum#u32 Nothing#0 | Grant#1 | Finish#2 | Decide#3

type Row = rec
  view int,
  thread int,
  last int,
  need Need

-- How many rows there are.
fn work pane ref files.Browser -> int = {
  use std.ui
  if files.opening then return 0
  var rows = newest ()
  ui.box { w = ui.FILL, padx = 20, pady = 20, gap = 10 } {
    ui.box { row = true, w = ui.FILL, gap = 6, across = ui.Center } {
      files.heading "Work"
      ui.rect { w = ui.FILL }
      if rows.len > 0 && files.ready () && files.button 63 "New Conversation..." ui.icons.Talk true then {
        files.reveal pane (views.home rows[0].view)
        files.edit pane files.NewTalk ""
      }
      if files.ready () && files.button 62 "New Project..." ui.icons.Plus false then files.edit pane files.NewProject ""
    }
    for i in 0..rows.len { row pane (ref rows[i]) }
    if rows.len == 0 then ui.para "A project holds a program's files. Each change gets a branch with a conversation of its own." look.colors.quiet
  }
  files.rule ()
  rows.len
}

fn newest -> buffer MOST Row = {
  var out = buffer MOST Row
  for v in views.PERSONAL + 1..views.all.len {
    if !listed v then continue
    let r = read v
    var place = out.len
    while place > 0 && before r out[place - 1] { place = place - 1 }
    if place == MOST then continue
    if out.len < MOST then push out r
    var i = out.len - 1
    while i > place {
      out[i] = out[i - 1]
      i = i - 1
    }
    out[place] = r
  }
  out
}

fn before a Row, b Row -> bool = if a.need != b.need then u32 a.need > u32 b.need else if a.last != b.last then a.last > b.last else a.view > b.view

-- Main is where work ends, so it has a row only while somebody speaks there
-- or the project has no branch yet.
fn listed v int -> bool = {
  if !branch v then return false
  if views.all[v].selector.branch != std.fs.MAIN || views.spoken v > 0 then return true
  for i in views.PERSONAL + 1..views.all.len {
    if i != v && branch i && std.ap.equal (views.filesystem i) (views.filesystem v) then return false
  }
  true
}

-- A branch that somebody can still save in, and no revision or review.
fn branch v int -> bool = views.all[v].source == views.PERSONAL && !views.exact v && !views.all[v].closed && views.granted v

fn read v int -> Row = {
  let t = views.thread v
  var r = Row { view = v, thread = t, last = -1 }
  if t >= 0 then for m in 0..data.messages.len { if data.messages[m].thread == t then r.last = m }
  r.need = if tests.asks v then Decide else if review.begun v then Finish else if t >= 0 && data.waiting t > 0 && agents.offered v && !agents.allowed v then Grant else Nothing
  r
}

fn says r ref Row -> buffer 128 byte = {
  var out = buffer 128 byte
  match r.need {
    Decide => data.add128 (ref out) "Asks you to review its changes"
    Finish => data.add128 (ref out) "Your review is not finished"
    Grant => data.add128 (ref out) "Your message waits. Agents cannot open this branch"
    Nothing => if r.thread < 0 then data.add128 (ref out) "No messages yet" else if data.activity[r.thread].len > 0 && agents.allowed r.view then data.add128 (ref out) data.activity[r.thread] else if data.waiting r.thread > 0 && agents.allowed r.view then data.add128 (ref out) (if agents.missing r.view then "Its agent cannot answer" else "Waiting for an agent") else if r.last >= 0 then {
      data.add128 (ref out) (if data.messages[r.last].who == data.Person then "You" else data.messages[r.last].author)
      data.add128 (ref out) ": "
      let text = data.text r.last
      var end = 0
      while end < text.len && text[end] != 10 { end = end + 1 }
      data.add128 (ref out) text[0..look.fit text[0..end] (128 - out.len)]
    }
  }
  out
}

fn row pane ref files.Browser, r ref Row = {
  use std.ui
  let p = ui.press (5000 + r.view) { row = true, w = ui.FILL, h = 52, padx = 8, gap = 9, across = ui.Center, radius = 4, hover = look.colors.hover } {
    look.icon (if r.need == Finish then ui.icons.Checkmark else ui.icons.Talk) look.colors.text
    ui.box { w = ui.FILL, gap = 2 } {
      ui.cuttitle (views.location (views.top r.view)) look.colors.text ui.Start
      ui.cutat (says r) (if r.need == Nothing then look.colors.quiet else look.colors.text) ui.Start (ui.latin.medium ()) (11 * 64)
    }
    look.icon ui.icons.ChevronRight look.colors.text
  }
  if p.clicked then files.reveal pane (views.conversation r.view)
}
