-- sys.home.panel: the thread panel (docs/home.md 2 and 3), on the dark
-- chrome: the current thread's conversation, and the composer, with the
-- chip of what is selected above the field.

-- The panel, w wide: what is in it is laid out for any w of 280 or more.
-- Its parts are keyed, since the refusal's line comes and goes before
-- the composer, whose field keeps the keys.
fn view w int = {
  use std.ui
  data.wantthreads ()
  ui.box { w = w, h = ui.FILL, color = look.colors.chrome } {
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
    ui.box { w = ui.FILL, h = ui.FILL, padx = 16, along = ui.Center, gap = 4 } {
      var line = buffer 64 byte
      data.add (ref line) data.threads[t].name
      data.add (ref line) " has no conversation of its own."
      note line room
      note "Ask here, and a new thread starts from it." room
    }
    return
  }
  let wide = room * 8 / 9
  ui.box { w = ui.FILL, h = ui.FILL, padx = 16, pady = 16, gap = 16, along = ui.End, scroll = true, tail = true } {
    var answered = -1
    for m in 0..data.messages.len {
      if data.messages[m].thread == t && data.answers m then answered = m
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
          if over then note (data.text m) room else if started then note (whence m) room else waiting room
        } else if who == data.Note then note (data.text m) room else if who == data.Card then card m wide else look.bubble (data.text m) (who == data.Person) wide
      }
    }
    if working then doing t room else if waits && !over && (started || opening < first) then waiting room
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
fn unanswered -> str = {
  if llm.on && !llm.loaded then return "Loading model..."
  if llm.on && !llm.running current then return "Queued for the G model..."
  if data.agent.len > 0 then "Waiting for agent..." else "No agent connected"
}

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
-- does, wrapped when long. It shimmers (lit), which is the scene's
-- motion: Home takes no turn for it.
fn doing t int, room int = {
  var line = buffer 512 byte
  if data.agent.len > 0 then data.addtext (ref line) data.agent else data.addtext (ref line) "The agent"
  data.addtext (ref line) ": "
  data.addtext (ref line) data.activity[t]
  lit line room
}

-- The note that a thread waits (unanswered). It shimmers while an agent
-- is named in a Home that is live, which is while an answer may come:
-- the sample names an agent and has none.
fn waiting room int = if data.live && data.agent.len > 0 then lit (unanswered ()) room else note (unanswered ()) room

-- The first message of thread t's that the conversation shows: the last
-- SHOWN_MAX of them at most, and no more of their texts than SHOWN_BYTES,
-- and only as many whole messages as the element and scene budgets can show.
-- Reserve 42 elements and scene nodes for the history notice, activity,
-- refusal, composer with its chip, and sign-in dialog with both actions.
-- The dialog's secret field can draw a node for each visible dot. Keep
-- the reserve even when the dialog is closed so opening it keeps the
-- same history. Count the draft's additional rows separately (draftcost).
-- What a message costs is its text's, shaped and wrapped as it is drawn
-- (messagecost). The sharing dialog's installed list needs three elements
-- per pin line. Reserve space for the editor's visible rows, selection,
-- controls and diagnostic, or the whole read-only page.
-- Bound the 440-point field's row boxes, selections and two partial
-- packets per row, plus controls. Allow a placement and a source byte
-- per ASCII glyph across packets. Count the entire field so scrolling
-- cannot bring unbudgeted rows into view.
-- A change of face starts another packet. Each non-ASCII scalar
-- has at least two bytes, enough for a switch and a switch back.
-- Keys can open after the panel is described. Reserve the largest
-- layout even then, with five rows, one box and 47 button/label pairs.
fn shownfrom t int, panelwidth int -> int = {
  use std.ui
  let width = look.max 1 (panelwidth * 8 / 9 - 24)
  let remaining = 42 + frame.remaining ()
  var elements = ui.ELEMENTS - ui.count - remaining
  var nodes = ui.NODES - chromenodes () - remaining
  if !data.concluded t then {
    let c = draftcost (panelwidth - 24)
    elements = elements - c.elements
    nodes = nodes - c.nodes
  }
  if data.activity[t].len > 0 then nodes = nodes - (textcost data.activity[t] panelwidth).nodes - (textcost data.agent panelwidth).nodes
  if data.refusal.len > 0 then nodes = nodes - (textcost data.refusal panelwidth).nodes
  if editor.phase == editor.Editing then {
    let cost = textcost editor.message (look.max 1 (look.min 800 ui.winw - 40))
    let rows = 440 / ui.latin.LINE + 2 + 2 * ui.OVERSCAN
    let perpacket = std.scene.store.TEXT_MAX / (std.scene.PLACEMENT + 1)
    let controls = 32 + 6 + 2 * 47
    elements = elements - cost.elements - 2 * rows - controls
    nodes = nodes - cost.nodes - 4 * rows - controls - editor.field.len / perpacket
    for b in editor.code[0..editor.field.len] {
      if b >= 128 then nodes = nodes - 1
      if nodes <= 0 then return data.messages.len
    }
  } else if editor.phase == editor.Viewing then {
    let page = editor.document[editor.offsets[editor.page]..editor.offsets[editor.page + 1]]
    let cost = textcost page (look.max 1 (look.min 800 ui.winw - 40))
    elements = elements - cost.elements - 16
    nodes = nodes - cost.nodes - 16
  }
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
-- A secret's dots are all counted, though the kit puts only those in
-- view: which those are the layout says, after the description.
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
      nodes = nodes + elementpackets i + e.dots
      if e.caretx > 0 then nodes = nodes + 1
      if e.selw > 0 then nodes = nodes + 1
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
  let marks = latin.breakmap r.source
  var nodes = 0
  var row = 0
  while row < r.glyphs.len {
    let end, next = latin.wrap r marks row e.w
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

-- What the composer's field takes beyond the field of one row that the
-- composer's share counts (shownfrom), its text wrapped at room, the
-- field's width inside its padding: for each further row its box and
-- its line, the list the rows are in and the room that leaves before
-- and after them; and a packet for each run of one face on a row, the
-- selection's box on each further row and the list's group. Every row
-- is counted, though the list describes only those near its view. Kept
-- while the text and the room are the same, as the
-- messages' costs are.
global countedtext buffer DRAFT byte

global countedroom int
global counted Cost

fn draftcost room int -> Cost = {
  use std.ui.latin
  let s = drafttext[0..draft.len]
  if countedroom == room && latin.identical s countedtext then return counted
  trim countedtext
  for b in s { push countedtext b }
  countedroom = room
  var rows = 0
  var nodes = 0
  var start = 0
  loop {
    let end, next = std.text.line_break.paragraph s start
    var run = latin.shaperun s[start..end] (latin.medium ())
    let marks = latin.breakmap run.source
    if run.glyphs.len == 0 then rows = rows + 1
    var row = 0
    while row < run.glyphs.len {
      let stop, after = latin.wrap (ref run) marks row room
      nodes = nodes + packets (ref run) row stop
      rows = rows + 1
      row = after
    }
    if end == s.len then break
    start = next
  }
  counted = Cost { 2 * rows + 2, nodes + rows }
  counted
}

-- What text costs drawn as Medium paragraphs width wide: an
-- element a line, an empty one too, and a packet per run of one face on
-- each row a line wraps to.
fn textcost text str, width int -> Cost = {
  var elements = 0
  var nodes = 0
  var start = 0
  loop {
    let end, next = std.text.line_break.paragraph text start
    elements = elements + 1
    if end > start then {
      use std.ui.latin
      var run = latin.shaperun text[start..end] (latin.medium ())
      let marks = latin.breakmap run.source
      var row = 0
      while row < run.glyphs.len {
        let stop, after = latin.wrap (ref run) marks row width
        nodes = nodes + packets (ref run) row stop
        row = after
      }
    }
    if end == text.len then break
    start = next
  }
  Cost { elements, nodes }
}

-- Text bodies are append-only. Replacing a message gives it a new offset.
-- Reuse its cost while its text and wrap width match.
type Cost = rec elements int, nodes int

type MessageCost = rec offset int, width int, cost Cost

global costs arr data.MESSAGES_MAX MessageCost

-- What message m costs in the conversation: a bubble its two boxes, its
-- fill and its text width wide in Medium; a card at most nine
-- elements and eight nodes besides its text, width wide; a note its box
-- and its text, room wide.
fn messagecost m int, width int, room int -> Cost = {
  let saved = ref costs[m]
  let offset = data.messages[m].offset
  if saved.offset == offset && saved.width == width then return saved.cost
  let who = data.messages[m].who
  let text = data.text m
  var cost = Cost { }
  if who == data.Person || who == data.Agent then {
    let c = textcost text width
    cost = Cost { c.elements + 2, c.nodes + 1 }
  } else if who == data.Card then {
    let c = textcost text width
    cost = Cost { c.elements + 9, c.nodes + 8 }
  } else {
    let c = textcost text room
    cost = Cost { c.elements + 1, c.nodes }
  }
  saved.offset = offset
  saved.width = width
  saved.cost = cost
  cost
}

const SHOWN_MAX int = 100
const SHOWN_BYTES int = 32768

-- A note in the chrome's grey: each of its lines centred, and wrapped
-- where it is longer than room.
fn note s str, room int = noted s look.colors.quiet room

-- A note that waits, shimmering (std.ui.shimmer): white, which the
-- shimmer draws at four tenths of its alpha between bands, the note's
-- own grey, and at all of it in a band. So a line that waits is never
-- fainter than one that does not.
fn lit s str, room int = std.ui.shimmer { noted s look.colors.text room }

fn noted s str, color u64, room int = {
  use std.ui
  ui.box { w = ui.FILL, across = ui.Center } {
    ui.latin.paragraph s color room (ui.latin.medium ())
  }
}

-- An agent's card, wide wide: what it asks to do, then the action and Not
-- now.
fn card m int, wide int = {
  use std.ui
  ui.box { w = wide, padx = 12, pady = 10, gap = 10, color = look.colors.button, radius = look.BUBBLEROUND } {
    ui.para (data.text m) look.colors.text
    ui.box { row = true, gap = look.GAP } {
      if look.button 1 "Reload" true then {
        data.answer m true
        ui.again ()
      }
      if look.button 2 "Not now" false then {
        data.answer m false
        ui.again ()
      }
    }
  }
}

-- Over the composer, why the last message was not kept, when it was
-- not: the store is full. The draft stays in the field.
fn refused = if data.refusal.len > 0 then {
  std.ui.box { w = std.ui.FILL, padx = 16, pady = 8 } { std.ui.para data.refusal look.colors.text }
}

-- ---- The composer ----

-- A light grey box 16 from the panel's sides and 12 from its bottom: in
-- it the chip of what is selected, a node or a cell, which rides on the
-- next message, and its cross that takes it off; then the field, of
-- many lines, which grows with its rows up to six and scrolls past
-- them. Enter appends what it holds to the current thread, which on
-- main starts one, and empties it; Shift and Enter is a line feed. Its
-- paste chord asks the clipboard, which answers later (sys.home.clip),
-- and its copy and its cut go there.
-- The composer has the keys once it is pressed, or once a character is
-- typed while the browser has them (sys.home.source).
-- What the chip shows goes before the message's words, by its full
-- name: it is what "this" in them means, and an agent reads the
-- message and not the screen. On a concluded thread, which no agent
-- answers, a line says so in its place and the composer lets go of the
-- keys, which a dialog's field keeps while one is open; the draft is
-- kept for the thread written in next.
fn composer = {
  use std.ui
  if data.concluded current then {
    if frame.front () == frame.HOME && ui.focus != 0 && !sign_in.dialog && !sharing.modal () && editor.phase == editor.Closed then ui.letgo ()
    ui.box { w = ui.FILL, padx = 16, pady = 8 } {
      ui.para (if data.threads[current].state == data.Landed then "This thread landed on main and is concluded: no agent answers it here. Write on main to start another." else "This thread was discarded and is kept to be read: no agent answers it here. Write on main to start another.") look.colors.quiet
    }
    ui.rect { h = 12 }
    return
  }
  ui.box { w = ui.FILL, padx = 16 } {
    ui.box { w = ui.FILL, pad = 4, color = look.colors.window, border = 0.5, bordercolor = look.colors.outline, radius = look.BUBBLEROUND } {
      let row = if selected == PageCell then cell.selectedrow () else -1
      if !nochip && (selected == PageNode || row >= 0) then chip row
      let submit = ui.latin.field 1 (ref draft) drafttext { w = ui.FILL, minh = 40, maxh = 118, padx = 8, pady = 11 } look.colors.text "Let's make something" look.colors.quiet (ui.latin.medium ()) { what gesture text =>
        if what == ui.edit.PASTE then clip.draftpaste gesture
        what != ui.edit.PASTE && clip.publish text
      }
      if submit then {
        if draft.len > 0 then {
          var about = buffer 512 byte
          if !nochip && selected == PageNode then {
            let full = data.fullname path[depth - 1]
            data.addtext (ref about) "About "
            data.addtext (ref about) full
            data.addtext (ref about) ": "
          } else if !nochip && row >= 0 then {
            let cell = look.num "About cell " selcell
            data.addtext (ref about) cell
            data.addtext (ref about) ", "
            data.addtext (ref about) data.cells[row].label
            data.addtext (ref about) ": "
          }
          let q = data.say current drafttext[0..draft.len] about
          if q >= 0 then {
            current = q
            let _ = ui.set (ref draft) drafttext ""
            nochip = true
            menu = false
          }
        }
        ui.again ()
      }
    }
  }
  ui.rect { h = 12 }
}

-- What is selected, on dark grey: the node's icon and path, or the
-- cell's label and machine, cut where it does not fit; the cross at the
-- right end takes it off the composer.
fn chip row int = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = look.ROW, padx = 7, gap = 6, across = ui.Center, color = look.colors.button, radius = look.CHIPROUND } {
    var name = buffer 64 byte
    if selected == PageNode then {
      let e = path[depth - 1]
      look.icon (look.kindicon data.entries[e].kind) look.colors.text
      name = look.path (data.fullname e)
    } else {
      look.icon ui.icons.Circle look.colors.text
      data.add (ref name) data.cells[row].label
      data.add (ref name) " on "
      data.add (ref name) data.machines[data.cells[row].machine].name
    }
    ui.cut name look.colors.text ui.Start
    ui.press 1 { w = look.ICON, h = look.ICON } { p =>
      if p.clicked then {
        nochip = true
        ui.again ()
      }
      look.icon ui.icons.Cross look.colors.text
    }
  }
}
