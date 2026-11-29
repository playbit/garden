-- sys.home.panel: the thread panel (docs/home.md 2 and 3), on the dark
-- chrome: the menu's list of threads at its top while the top bar's
-- thread is pressed; the current thread's conversation; and the composer,
-- with the chip of what is selected above the field.

global weight int = std.text.variation.DEFAULT
global coord int

-- The panel, w wide: what is in it is laid out for any w of 280 or more.
-- Its parts are keyed, since the menu's list and the refusal's line come
-- and go before the others: the conversation keeps where it was scrolled
-- to, and the composer's field the keys, whichever of them are there.
fn view w int = {
  coord = std.text.variation.coord weight
  data.wantthreads ()
  std.ui.open std.ui.Box { w = w, h = std.ui.FILL, color = look.CHROME }
  if menu then {
    std.ui.key 1
    threads w
  }
  std.ui.key 2
  conversation (w - 32)
  std.ui.key 3
  refused ()
  std.ui.key 4
  composer ()
  std.ui.close ()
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
  let t = current
  if data.threads[t].state == data.Branch then {
    std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, padx = 16, along = std.ui.Center, gap = 4 }
    var line = buffer 64 byte
    data.add (ref line) data.threads[t].name
    data.add (ref line) " has no conversation of its own."
    note line room
    note "Ask here, and a new thread starts from it." room
    std.ui.close ()
    return
  }
  let wide = room * 8 / 9
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, padx = 16, pady = 16, gap = 16, along = std.ui.End, scroll = true, tail = true }
  var answered = -1
  for m in 0..data.messages.len {
    let who = data.messages[m].who
    if data.messages[m].thread == t && (who == data.Agent || who == data.Card) then answered = m
  }
  let working = data.activity[t].len > 0
  let over = data.concluded t
  let started = answered >= 0 || working
  let opening = startnote t
  let first = shownfrom t
  var earlier = 0
  for m in 0..first { if data.messages[m].thread == t then earlier = earlier + 1 }
  if earlier > 0 then note (look.num2 earlier (if earlier == 1 then " earlier message is not shown" else " earlier messages are not shown")) room
  var waits = false
  for m in first..data.messages.len {
    if data.messages[m].thread == t then {
      let who = data.messages[m].who
      if who == data.Person && m > answered then waits = true
      std.ui.key m
      if m == opening then {
        if over then note (data.text m) room else if started then note (whence m) room else note (unanswered ()) room
      } else if who == data.Note then note (data.text m) room else if who == data.Card then card m wide else look.bubble (data.text m) (who == data.Person) wide
    }
  }
  if working then doing t room else if waits && !over && (started || opening < first) then note (unanswered ()) room
  std.ui.close ()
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
-- and only as many whole messages as the remaining kit elements can show.
-- The history notice, activity and refusal take two elements each. The
-- composer needs up to 18 with its weight row and selection chip. Keep
-- another 18 for the sign-in dialog, including its error and both buttons,
-- so opening it doesn't change which messages are shown.
-- A note takes up to two elements and a card takes nine. A bubble uses
-- two containers and one element per physical line, including empty lines.
-- The sharing dialog's installed list needs three elements per pin line.
fn shownfrom t int -> int = {
  var room = std.ui.ELEMENTS - std.ui.count - (6 + 18 + 18)
  if sharing.phase == sharing.Entry then {
    var i = 0
    while i < sharing.pins.len {
      i = real.lineend sharing.pins i + 1
      room = room - 3
    }
  }
  var bytes = 0
  var n = 0
  var m = data.messages.len
  while m > 0 {
    let k = m - 1
    if data.messages[k].thread == t then {
      if n == SHOWN_MAX || bytes + data.messages[k].len > SHOWN_BYTES then return m
      let who = data.messages[k].who
      var elements = 2
      if who == data.Card then elements = 9 else if who == data.Person || who == data.Agent then {
        elements = 3
        for c in data.text k { if c == 10 then elements = elements + 1 }
      }
      if elements > room then return m
      room = room - elements
      bytes = bytes + data.messages[k].len
      n = n + 1
    }
    m = k
  }
  0
}

const SHOWN_MAX int = 100
const SHOWN_BYTES int = 32768

-- A note in the chrome's grey: centred on a line, or wrapped when it is
-- longer than room.
fn note s str, room int = {
  if look.cells s * std.text.departure.CELLW > room then {
    std.ui.para s look.DIMCHROME
    return
  }
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, along = std.ui.Center }
  std.ui.text s look.DIMCHROME
  std.ui.close ()
}

-- An agent's card, wide wide: what it asks to do, then the action and Not
-- now.
fn card m int, wide int = {
  std.ui.open std.ui.Box { w = wide, padx = 12, pady = 10, gap = 10, color = look.DARKGREY }
  std.ui.para (data.text m) look.ONCHROME
  std.ui.open std.ui.Box { row = true, gap = look.GAP }
  if look.darkbutton 1 "Reload" true then {
    data.answer m true
    std.ui.again ()
  }
  if look.darkbutton 2 "Not now" false then {
    data.answer m false
    std.ui.again ()
  }
  std.ui.close ()
  std.ui.close ()
}

-- Over the composer, why the last message was not kept, when it was
-- not: the store is full. The draft stays in the field.
fn refused = if data.refusal.len > 0 then {
  std.ui.open std.ui.Box { w = std.ui.FILL, padx = 16, pady = 8 }
  std.ui.para data.refusal look.ONCHROME
  std.ui.close ()
}

-- ---- The menu of threads ----

-- The list the top bar's thread opens, at the panel's top, from 5 right
-- of its left edge to 32 from its right, on the selected row's grey:
-- the open threads, then Review changes, which shows the current
-- thread's page. Taller than half the window, the threads scroll. main,
-- stable, New thread and the archived threads are the browser's. The
-- open threads' changes are asked for, for their dots.
fn threads w int = {
  var n = 0
  for t in 0..data.threads.len {
    if data.threads[t].state == data.Open then {
      data.wantchanges t
      n = n + 1
    }
  }
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL }
  std.ui.box std.ui.Box { w = 5 }
  std.ui.open std.ui.Box { w = look.max 0 (w - 37), pady = 4, color = look.SELCHROME }
  if n > 0 then {
    std.ui.open std.ui.Box { w = std.ui.FILL, h = look.min (n * MENUROW) (look.max MENUROW (std.ui.winh / 2 / MENUROW * MENUROW)), scroll = true }
    for t in 0..data.threads.len { if data.threads[t].state == data.Open then threadrow t }
    std.ui.close ()
    std.ui.rule look.CHROME
  }
  let p = std.ui.press 9999 std.ui.Box { row = true, w = std.ui.FILL, h = MENUROW, across = std.ui.Center }
  if p.hovered then std.ui.paint look.DARKGREY
  if p.clicked then {
    menu = false
    choose PageSource
  }
  std.ui.box std.ui.Box { w = 8 + 2 * look.ICON + 2 * MENUGAP }
  std.ui.text "Review changes" look.ONCHROME
  std.ui.close ()
  std.ui.close ()
  std.ui.close ()
}

-- A row of the menu's list, and what parts its icons and its name.
const MENUROW int = 28

const MENUGAP int = 6

-- Open thread t in the menu's list: a check mark before the current one,
-- its icon, its name, cut where it does not fit, and a dot when it has
-- changes. A press makes it current.
fn threadrow t int = {
  let p = std.ui.press (t + 1) std.ui.Box { row = true, w = std.ui.FILL, h = MENUROW, padx = 8, gap = MENUGAP, across = std.ui.Center }
  if p.clicked then pickthread t
  if p.hovered then std.ui.paint look.DARKGREY
  if t == current then std.ui.icon std.ui.icons.Checkmark true else look.blank ()
  std.ui.icon std.ui.icons.Things true
  std.ui.cut data.threads[t].name look.ONCHROME std.ui.Start
  if data.changecount t > 0 then look.dot true else look.blank ()
  std.ui.close ()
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
  if data.concluded current then {
    if std.ui.focus != 0 then std.ui.letgo ()
    std.ui.open std.ui.Box { w = std.ui.FILL, padx = 16, pady = 8 }
    std.ui.para (if data.threads[current].state == data.Landed then "This thread landed on main and is concluded: no agent answers it here. Write on main to start another." else "This thread was discarded and is kept to be read: no agent answers it here. Write on main to start another.") look.DIMCHROME
    std.ui.close ()
    std.ui.box std.ui.Box { h = 12 }
    return
  }
  std.ui.open std.ui.Box { w = std.ui.FILL, padx = 16 }
  std.ui.open std.ui.Box { w = std.ui.FILL, pad = 4, color = look.LIGHTGREY }
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, h = look.ROW, padx = 8, gap = 6, across = std.ui.Center }
  std.ui.text (look.num "Weight " weight) look.BLACK
  if look.darkbutton 1 "-" false && weight > std.text.variation.MIN then {
    weight = weight - 100
    std.ui.again ()
  }
  if look.darkbutton 2 "+" false && weight < std.text.variation.MAX then {
    weight = weight + 100
    std.ui.again ()
  }
  std.ui.close ()
  if !nochip && (selected == PageNode || selected == PageCell && data.cellindex selcell >= 0) then chip ()
  let submit = std.ui.latin.field 1 (ref draft) std.ui.Box { w = std.ui.FILL, h = 40, padx = 8, pady = 11 } look.BLACK "Let's make something" look.GREY coord { ticket =>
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
        draft = std.ui.latin.Field { }
        nochip = true
        menu = false
      }
    }
    std.ui.again ()
  }
  std.ui.close ()
  std.ui.close ()
  std.ui.box std.ui.Box { h = 12 }
}

-- What is selected, on dark grey: the node's icon and path, or the
-- cell's label and machine, cut where it does not fit; the cross at the
-- right end takes it off the composer.
fn chip = {
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, h = look.ROW, padx = 7, gap = 6, across = std.ui.Center, color = look.DARKGREY }
  var name = buffer 64 byte
  if selected == PageNode then {
    let e = path[depth - 1]
    std.ui.icon (look.kindicon data.entries[e].kind) true
    name = look.path (data.fullname e)
  } else {
    let c = data.cellindex selcell
    std.ui.icon std.ui.icons.Circle true
    if c >= 0 then {
      data.add (ref name) data.cells[c].label
      data.add (ref name) " on "
      data.add (ref name) data.machines[data.cells[c].machine].name
    }
  }
  std.ui.cut name look.ONCHROME std.ui.Start
  let p = std.ui.press 1 std.ui.Box { w = look.ICON, h = look.ICON }
  if p.clicked then {
    nochip = true
    std.ui.again ()
  }
  std.ui.icon std.ui.icons.Cross true
  std.ui.close ()
  std.ui.close ()
}
