-- sys.home.panel: the thread panel (docs/home.md 2 and 3), on the dark
-- chrome: the menu's list of threads at its top while the top bar's
-- thread is pressed; the current thread's conversation; and the composer,
-- with the chip of what is selected above the field.

global weight int = std.ui.latin.MEDIUM
global coord int

-- The panel, w wide: what is in it is laid out for any w of 280 or more.
-- Its parts are keyed, since the menu's list and the refusal's line come
-- and go before the others: the conversation keeps where it was scrolled
-- to, and the composer's field the keys, whichever of them are there.
fn view w int = {
  use std.ui
  coord = std.text.variation.coord weight
  data.wantthreads ()
  ui.box ui.Box { w = w, h = ui.FILL, color = look.CHROME } {
    if menu then {
      ui.key 1
      threads w
    }
    ui.key 2
    conversation (w - 32)
    ui.key 3
    refused ()
    ui.key 4
    composer ()
  }
}

-- ---- The conversation ----

-- The current thread's messages, newest at the bottom, 16 from the
-- panel's sides and 16 apart, in room: a person's bubbles at the right,
-- an agent's at the left, notes centred, an agent's card with its
-- buttons, and at the foot what the agent does in the thread, or, under
-- a message that waits, a person's after the last of an agent's, that it
-- waits, unless the first note says so already. A branch has none.
-- The note Home wrote when the thread started says how the thread
-- stands: that it waits, until an agent answered or works in it, then
-- where it started and which agent answers. A concluded thread waits for
-- nothing, since no agent answers it: the note is shown as it is kept.
fn conversation room int = {
  use std.ui
  let t = current
  if data.threads[t].state == data.Branch then {
    ui.box ui.Box { w = ui.FILL, h = ui.FILL, padx = 16, along = ui.Center, gap = 4 } {
      var line = buffer 64 byte
      data.add (ref line) data.threads[t].name
      data.add (ref line) " has no conversation of its own."
      note line room
      note "Ask here, and a new thread starts from it." room
    }
    return
  }
  let wide = room * 8 / 9
  ui.box ui.Box { w = ui.FILL, h = ui.FILL, padx = 16, pady = 16, gap = 16, along = ui.End, scroll = true, tail = true } {
    var answered = -1
    for m in 0..data.messages.len {
      let who = data.messages[m].who
      if data.messages[m].thread == t && (who == data.Agent || who == data.Card) then answered = m
    }
    let working = data.activity[t].len > 0
    let over = data.concluded t
    let started = answered >= 0 || working
    let opening = startnote t
    let first = shownfrom t room
    var earlier = 0
    for m in 0..first { if data.messages[m].thread == t then earlier = earlier + 1 }
    if earlier > 0 then note (look.num2 earlier (if earlier == 1 then " earlier message is not shown" else " earlier messages are not shown")) room
    var waits = false
    for m in first..data.messages.len {
      if data.messages[m].thread == t then {
        let who = data.messages[m].who
        if who == data.Person && m > answered then waits = true
        ui.key m
        if m == opening then {
          if over then note (data.text m) room else if started then note (whence m) room else note (unanswered ()) room
        } else if who == data.Note then note (data.text m) room else if who == data.Card then card m wide else look.bubble (data.text m) (who == data.Person) wide
      }
    }
    if working then doing t room else if waits && !over && (started || opening < first) then note (unanswered ()) room
  }
}

-- The note Home writes when a thread starts (data.say), which the
-- conversation shows as how the thread stands; what is stored stays.
const STARTED str = "Started thread from "

-- Thread t's first note when it is the one Home wrote when the thread
-- started: its index of data.messages, else -1.
fn startnote t int -> int = {
  for m in 0..data.messages.len {
    if data.messages[m].thread == t && data.messages[m].who == data.Note then {
      let s = data.text m
      if s.len >= STARTED.len && data.same s[0..STARTED.len] STARTED then return m
      return -1
    }
  }
  -1
}

-- A message that waits, as the conversation says it: for the agent
-- named, or for none.
fn unanswered -> str = if data.agent.len > 0 then "Waiting for agent..." else "No agent connected"

-- The first note m once an agent answered or works: where the thread
-- started and, when one is named, the agent that answers it.
fn whence m int -> buffer 512 byte = {
  let s = data.text m
  var line = buffer 512 byte
  data.addtext (ref line) "Starting from "
  data.addtext (ref line) s[STARTED.len..s.len]
  if data.agent.len > 0 then {
    data.addtext (ref line) " ("
    data.addtext (ref line) data.agent
    data.addtext (ref line) ")"
  }
  line
}

-- At the foot of thread t's conversation while the agent works in it:
-- the agent's name, "The agent" when none is named, and what it said it
-- does, wrapped when long.
fn doing t int, room int = {
  var line = buffer 512 byte
  if data.agent.len > 0 then data.addtext (ref line) data.agent else data.addtext (ref line) "The agent"
  data.addtext (ref line) ": "
  data.addtext (ref line) data.activity[t]
  note line room
}

-- The first message of thread t's that the conversation shows: the last
-- SHOWN_MAX of them at most, and no more of their texts than SHOWN_BYTES,
-- and only as many whole messages as the element and scene budgets can show.
-- The history notice, activity and refusal take two elements each. The
-- composer needs up to 18 with its weight row and selection chip. Keep
-- another 18 for the sign-in dialog, including its error and both buttons,
-- so opening it doesn't change which messages are shown.
-- What a message costs is its text's, shaped and wrapped as it is drawn
-- (messagecost). The sharing dialog's installed list needs three elements
-- per pin line.
fn shownfrom t int, panelwidth int -> int = {
  use std.ui
  let width = look.max 1 (panelwidth * 8 / 9 - 24)
  let remaining = 6 + 18 + 18
  var elements = ui.ELEMENTS - ui.count - remaining
  var nodes = ui.NODES - chromenodes () - remaining
  if draft.len > 0 && !data.concluded t then nodes = nodes - draftpackets ()
  if data.activity[t].len > 0 then nodes = nodes - (textcost data.activity[t] panelwidth (ui.latin.medium ())).nodes - (textcost data.agent panelwidth (ui.latin.medium ())).nodes
  if data.refusal.len > 0 then nodes = nodes - (textcost data.refusal panelwidth (ui.latin.medium ())).nodes
  if sharing.phase == sharing.Entry then {
    var i = 0
    while i < sharing.pins.len {
      i = real.lineend sharing.pins i + 1
      elements = elements - 3
      nodes = nodes - 3
    }
  }
  var bytes = 0
  var n = 0
  var m = data.messages.len
  while m > 0 {
    let k = m - 1
    if data.messages[k].thread == t then {
      if n == SHOWN_MAX || bytes + data.messages[k].len > SHOWN_BYTES then return m
      let cost = messagecost k width panelwidth
      if cost.elements > elements || cost.nodes > nodes then return m
      elements = elements - cost.elements
      nodes = nodes - cost.nodes
      bytes = bytes + data.messages[k].len
      n = n + 1
    }
    m = k
  }
  0
}

-- The scene nodes of what has been described so far: the main view, the
-- top bar and whatever of the panel came before the conversation. An
-- inspector diagnostic is one text element but can take many packets.
fn chromenodes -> int = {
  use std.ui
  var nodes = 0
  var measured = false
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind == ui.BoxElement then {
      if e.b.color != 0 || e.press then nodes = nodes + 1
      if e.shows then nodes = nodes + 1
      if e.b.clip || e.b.scroll then nodes = nodes + 1
    } else if e.kind == ui.TextElement then {
      if (e.wrap || e.cut) && !measured then {
        ui.widths true
        measured = true
      }
      nodes = nodes + elementpackets i
      if e.caret > 0 then nodes = nodes + 1
      if e.caret > 0 && e.caret - 1 != e.anchor then nodes = nodes + 1
    } else nodes = nodes + 1
  }
  nodes
}

-- The packets text element i takes when drawn: a packet per run of glyphs
-- of one face, up to the payload limit, on each row it wraps to; a line
-- cut where it is longer than its element at most all its glyphs' and
-- the three dots'.
fn elementpackets i int -> int = {
  use std.ui.latin
  let e = ref std.ui.els[i]
  let r = ref latin.lines[e.off].run
  if e.cut && latin.across r.advance > e.w then return packets r 0 r.glyphs.len + 1
  if e.cut || !e.wrap then return packets r 0 r.glyphs.len
  var nodes = 0
  var row = 0
  while row < r.glyphs.len {
    let end, next = latin.wrap r row e.w
    nodes = nodes + packets r row end
    row = next
  }
  nodes
}

-- The packets glyphs start to end of run r are drawn in
-- (std.ui.latin.packetend).
fn packets r ref std.text.Run, start int, end int -> int = {
  var n = 0
  var j = start
  var told = start
  while j < end {
    n = n + 1
    let last, upto = std.ui.latin.packetend r j end told
    j = last
    told = upto
  }
  n
}

-- The composer draws one unwrapped line. Cache its face and payload packet
-- count across unchanged frames, as we cache the message costs below.
global countedtext buffer 256 byte

global countedcoord int
global countedpackets int

fn draftpackets -> int = {
  let s = draft.text[0..draft.len]
  if countedcoord == coord && std.ui.latin.identical s countedtext then return countedpackets
  trim countedtext
  for b in s { push countedtext b }
  countedcoord = coord
  var run = std.ui.latin.shaperun s coord
  countedpackets = packets (ref run) 0 run.glyphs.len
  countedpackets
}

-- What text costs drawn as paragraphs width wide at the weight coord: an
-- element a line, an empty one too, and a packet per run of one face on
-- each row a line wraps to.
fn textcost text str, width int, coord int -> Cost = {
  var elements = 0
  var nodes = 0
  var start = 0
  for i in 0..text.len + 1 {
    if i == text.len || text[i] == 10 then {
      elements = elements + 1
      if i > start then {
        var run = std.ui.latin.shaperun text[start..i] coord
        var row = 0
        while row < run.glyphs.len {
          let end, next = std.ui.latin.wrap (ref run) row width
          nodes = nodes + packets (ref run) row end
          row = next
        }
      }
      start = i + 1
    }
  }
  Cost { elements, nodes }
}

-- Text bodies are append-only. Replacing a message gives it a new offset.
-- Reuse its cost while its text, wrap width and Inter weight match.
type Cost = rec elements int, nodes int

type MessageCost = rec
  offset int,
  width int,
  coord int,
  cost Cost

global costs arr data.MESSAGES_MAX MessageCost

-- What message m costs in the conversation: a bubble its two boxes, its
-- fill and its text width wide at the panel's weight; a card at most nine
-- elements and eight nodes besides its text, width wide; a note its box
-- and its text, room wide.
fn messagecost m int, width int, room int -> Cost = {
  let saved = ref costs[m]
  let offset = data.messages[m].offset
  if saved.offset == offset && saved.width == width && saved.coord == coord then return saved.cost
  let who = data.messages[m].who
  let text = data.text m
  var cost = Cost { }
  if who == data.Person || who == data.Agent then {
    let c = textcost text width coord
    cost = Cost { c.elements + 2, c.nodes + 1 }
  } else if who == data.Card then {
    let c = textcost text width (std.ui.latin.medium ())
    cost = Cost { c.elements + 9, c.nodes + 8 }
  } else {
    let c = textcost text room (std.ui.latin.medium ())
    cost = Cost { c.elements + 1, c.nodes }
  }
  saved.offset = offset
  saved.width = width
  saved.coord = coord
  saved.cost = cost
  cost
}

const SHOWN_MAX int = 100
const SHOWN_BYTES int = 32768

-- A note in the chrome's grey: each of its lines centred, and wrapped
-- where it is longer than room.
fn note s str, room int = {
  use std.ui
  ui.box ui.Box { w = ui.FILL, across = ui.Center } {
    ui.latin.paragraph s look.DIMCHROME room (ui.latin.medium ())
  }
}

-- An agent's card, wide wide: what it asks to do, then the action and Not
-- now.
fn card m int, wide int = {
  use std.ui
  ui.box ui.Box { w = wide, padx = 12, pady = 10, gap = 10, color = look.DARKGREY, radius = look.BUBBLEROUND } {
    ui.para (data.text m) look.ONCHROME
    ui.box ui.Box { row = true, gap = look.GAP } {
      if look.darkbutton 1 "Reload" true then {
        data.answer m true
        ui.again ()
      }
      if look.darkbutton 2 "Not now" false then {
        data.answer m false
        ui.again ()
      }
    }
  }
}

-- Over the composer, why the last message was not kept, when it was
-- not: the store is full. The draft stays in the field.
fn refused = if data.refusal.len > 0 then {
  use std.ui
  ui.box ui.Box { w = ui.FILL, padx = 16, pady = 8 } { ui.para data.refusal look.ONCHROME }
}

-- ---- The menu of threads ----

-- The list the top bar's thread opens, at the panel's top, from 5 right
-- of its left edge to 32 from its right, on the selected row's grey:
-- the open threads, then Review changes, which shows the current
-- thread's page. Taller than half the window, the threads scroll. main,
-- stable, New thread and the archived threads are the browser's. The
-- open threads' changes are asked for, for their dots.
fn threads w int = {
  use std.ui
  var n = 0
  for t in 0..data.threads.len {
    if data.threads[t].state == data.Open then {
      data.wantchanges t
      n = n + 1
    }
  }
  ui.box ui.Box { row = true, w = ui.FILL } {
    ui.rect ui.Box { w = 5 }
    ui.box ui.Box { w = look.max 0 (w - 37), pady = 4, color = look.SELCHROME, radius = look.CARDROUND } {
      if n > 0 then {
        ui.box ui.Box { w = ui.FILL, h = look.min (n * MENUROW) (look.max MENUROW (ui.winh / 2 / MENUROW * MENUROW)), scroll = true } {
          for t in 0..data.threads.len { if data.threads[t].state == data.Open then threadrow t }
        }
        ui.rule look.CHROME
      }
      ui.press 9999 ui.Box { row = true, w = ui.FILL, h = MENUROW, across = ui.Center, radius = look.ROUND, hover = look.DARKGREY } { p =>
        if p.clicked then {
          menu = false
          choose PageSource
        }
        ui.rect ui.Box { w = 8 + 2 * look.ICON + 2 * MENUGAP }
        ui.text "Review changes" look.ONCHROME
      }
    }
  }
}

-- A row of the menu's list, and what parts its icons and its name.
const MENUROW int = 28

const MENUGAP int = 6

-- Open thread t in the menu's list: a check mark before the current one,
-- its icon, its name, cut where it does not fit, and a dot when it has
-- changes. A press makes it current.
fn threadrow t int = {
  use std.ui
  ui.press (t + 1) ui.Box { row = true, w = ui.FILL, h = MENUROW, padx = 8, gap = MENUGAP, across = ui.Center, radius = look.ROUND, hover = look.DARKGREY } { p =>
    if p.clicked then pickthread t
    if t == current then ui.icon ui.icons.Checkmark true else look.blank ()
    ui.icon ui.icons.Things true
    ui.cut data.threads[t].name look.ONCHROME ui.Start
    if data.changecount t > 0 then look.dot true else look.blank ()
  }
}

-- ---- The composer ----

-- A light grey box 16 from the panel's sides and 12 from its bottom: in
-- it the chip of what is selected, a node or a cell, which rides on the
-- next message, and its cross that takes it off; then the field. Enter
-- appends what it holds to the current thread, which on main starts one.
-- The composer has the keys once it is pressed, or once a character is
-- typed while the browser has them (sys.home.source).
-- What the chip shows goes before the message's words, by its full
-- name: it is what "this" in them means, and an agent reads the
-- message and not the screen. On a concluded thread, which no agent
-- answers, a line says so in its place and the composer lets go of the
-- keys; the draft is kept for the thread written in next.
fn composer = {
  use std.ui
  if data.concluded current then {
    if ui.focus != 0 then ui.letgo ()
    ui.box ui.Box { w = ui.FILL, padx = 16, pady = 8 } {
      ui.para (if data.threads[current].state == data.Landed then "This thread landed on main and is concluded: no agent answers it here. Write on main to start another." else "This thread was discarded and is kept to be read: no agent answers it here. Write on main to start another.") look.DIMCHROME
    }
    ui.rect ui.Box { h = 12 }
    return
  }
  ui.box ui.Box { w = ui.FILL, padx = 16 } {
    ui.box ui.Box { w = ui.FILL, pad = 4, color = look.LIGHTGREY, radius = look.BUBBLEROUND } {
      ui.box ui.Box { row = true, w = ui.FILL, h = look.ROW, padx = 8, gap = 6, across = ui.Center } {
        ui.text (look.num "Weight " weight) look.BLACK
        if look.darkbutton 1 "-" false && weight > std.text.variation.MIN then {
          weight = weight - 100
          ui.again ()
        }
        if look.darkbutton 2 "+" false && weight < std.text.variation.MAX then {
          weight = weight + 100
          ui.again ()
        }
      }
      if !nochip && (selected == PageNode || selected == PageCell && data.cellindex selcell >= 0) then chip ()
      let submit = ui.latin.field 1 (ref draft) ui.Box { w = ui.FILL, h = 40, padx = 8, pady = 11 } look.BLACK "Let's make something" look.GREY coord { ticket =>
        clip.draftpaste ticket
      }
      if submit then {
        if draft.len > 0 then {
          var about = buffer 512 byte
          if !nochip && selected == PageNode then {
            let full = data.fullname path[depth - 1]
            data.addtext (ref about) "About "
            data.addtext (ref about) full
            data.addtext (ref about) ": "
          } else if !nochip && selected == PageCell && data.cellindex selcell >= 0 then {
            let cell = look.num "About cell " selcell
            data.addtext (ref about) cell
            data.addtext (ref about) ", "
            data.addtext (ref about) data.cells[data.cellindex selcell].label
            data.addtext (ref about) ": "
          }
          let q = data.say current draft.text[0..draft.len] about
          if q >= 0 then {
            current = q
            draft = ui.Field { }
            nochip = true
            menu = false
          }
        }
        ui.again ()
      }
    }
  }
  ui.rect ui.Box { h = 12 }
}

-- What is selected, on dark grey: the node's icon and path, or the
-- cell's label and machine, cut where it does not fit; the cross at the
-- right end takes it off the composer.
fn chip = {
  use std.ui
  ui.box ui.Box { row = true, w = ui.FILL, h = look.ROW, padx = 7, gap = 6, across = ui.Center, color = look.DARKGREY, radius = look.CHIPROUND } {
    var name = buffer 64 byte
    if selected == PageNode then {
      let e = path[depth - 1]
      ui.icon (look.kindicon data.entries[e].kind) true
      name = look.path (data.fullname e)
    } else {
      let c = data.cellindex selcell
      ui.icon ui.icons.Circle true
      if c >= 0 then {
        data.add (ref name) data.cells[c].label
        data.add (ref name) " on "
        data.add (ref name) data.machines[data.cells[c].machine].name
      }
    }
    ui.cut name look.ONCHROME ui.Start
    ui.press 1 ui.Box { w = look.ICON, h = look.ICON } { p =>
      if p.clicked then {
        nochip = true
        ui.again ()
      }
      ui.icon ui.icons.Cross true
    }
  }
}
