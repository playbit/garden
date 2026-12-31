-- A passage of the draft rewritten by a language model (std.llm). The
-- person selects it, says what to change and reads the new text as it is
-- written. Only their press puts it in the draft, and undo takes it back.
--
-- Whoever opened the editor can give it a Channel to a model (Ask).
-- Without one nothing here shows. Each rewrite is a conversation of its own,
-- held by one coroutine. Stop, and the end of the editor, drop it.

type Phase = enum#u32 Closed#0 | Asking#1 | Working#2 | Ready#3

const SYSTEM str = "You edit text. The person gives an instruction and a passage. Reply with the new passage alone, with no introduction, quotation marks or code fence around it. Keep its language, markup and line breaks unless the instruction says otherwise."

-- Channels to the model and to the window's loop, which looks again at
-- each event of a conversation.
type Ends = rec models opt wchan std.llm.Open, poke opt wchan bool

global ends Ends

-- The conversation's coroutine. In a record, as sys.home.launch.Job is.
type Job = rec task opt task bool

global job Job
global phase Phase

-- What was selected, and where.
global passage buffer document.LIMIT byte

global start int

-- What the person asks for. It stays for the next passage.
global wish arr 256 byte

global wishfield std.ui.Field
global grab bool

-- The answer as it comes, with room for a code fence and space around a text
-- of document.LIMIT bytes (fit). Over: nothing more comes, and it is whole when
-- note does not say why it is not. While it comes, note says how far the model is.
const ANSWER int = document.LIMIT + 128

global answer buffer ANSWER byte
global over bool
global note buffer 192 byte

-- The new text, which the person can edit before it is used.
global text arr document.LIMIT byte

global field std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI }

fn say why str = {
  trim note
  for b in why { if note.len < 192 then push note b }
}

fn given models wchan std.llm.Open, poke wchan bool = { ends = Ends { Some models, Some poke } }

fn on -> bool = {
  let e = ref ends
  if let models = e.models then {
    e.models = Some models
    return true
  }
  false
}

-- ---- The conversation ----

-- The text of an answer so far, without a character that is not whole yet.
fn whole b str -> int = {
  var i = b.len
  while i > 0 && b.len - i < 3 && b[i - 1] & 192 == 128 { i = i - 1 }
  if i == 0 || b[i - 1] < 192 then return b.len
  let need = if b[i - 1] < 224 then 2 else if b[i - 1] < 240 then 3 else 4
  if b.len - i + 1 < need then i - 1 else b.len
}

fn nudge = {
  let e = ref ends
  let poke = if let p = e.poke then p else return
  e.poke = Some (clone poke)
  select {
    send poke true _ => { }
    default => { }
  }
}

-- One rewrite. What the person asked and selected does not change while it
-- runs. Returning drops the conversation, whatever the model was doing.
fn converse models wchan std.llm.Open -> bool = {
  var ask = buffer 4400 byte
  for b in "Instruction: " { push ask b }
  for b in wish[0..wishfield.len] { push ask b }
  for b in "\n\nPassage:\n" { push ask b }
  for b in passage { push ask b }
  hold models ask[0..ask.len]
  over = true
  nudge ()
  true
}

-- One that is refused meanwhile has its Done waiting.
fn hold models wchan std.llm.Open, ask str = {
  use std.llm
  var chat = if let c = llm.open models then c else {
    ends.models = None
    return say "The model has stopped."
  }
  let _ = llm.say (ref chat) llm.System SYSTEM && llm.say (ref chat) llm.User ask && llm.answer (ref chat) document.LIMIT
  for event in chat.events {
    match event {
      llm.Loading => say "Loading the model..."
      llm.Waiting ahead => waiting ahead
      llm.Piece part => {
        if answer.len + part.len > ANSWER then return say "The new text would exceed 4096 bytes."
        for b in part { push answer b }
        if !document.plain answer[0..whole answer] then return say "The model did not answer with text."
        say "Writing..."
      }
      llm.Done status why _ _ => {
        match status {
          llm.Stop => trim note
          llm.Limit => say "The model stopped before the text was whole."
          llm.Failed => {
            say "The model could not answer: "
            for b in why { if note.len < 192 then push note b }
          }
        }
        return
      }
    }
    nudge ()
  }
  say "The model has stopped."
}

fn waiting ahead int = {
  if ahead == 0 then return say "Reading..."
  trim note
  var digits = buffer 20 byte
  controls.decimal (ref digits) ahead
  for b in digits { push note b }
  for b in if ahead == 1 then " answer ahead" else " answers ahead" { push note b }
}

-- ---- What the person does ----

fn open = {
  start = std.ui.min document.field.anchor document.field.caret
  trim passage
  for b in selected () { push passage b }
  trim note
  phase = Asking
  grab = true
  std.ui.again ()
}

fn begin = {
  let e = ref ends
  let models = if let m = e.models then m else return
  e.models = Some (clone models)
  trim answer
  over = false
  say "Asking the model..."
  let _ = std.ui.set (ref field) text ""
  phase = Working
  job.task = Some (spawn coro converse models)
}

fn stop = {
  job.task = None
  trim note
  phase = Asking
  grab = true
  std.ui.again ()
}

fn close = {
  phase = Closed
  focus = true
  std.ui.again ()
}

-- The window's loop calls this after an event of the conversation. One that
-- ended without its whole text leaves the person at what they asked for.
-- The person may be typing in the file by now.
fn advance = {
  if phase != Working then return
  let shown = answer[0..std.ui.min answer.len document.LIMIT]
  let _ = std.ui.set (ref field) text shown[0..whole shown]
  if !over then return
  job.task = None
  if note.len == 0 then fit ()
  phase = if note.len == 0 then Ready else Asking
  if phase == Asking then grab = std.ui.focus == 0
}

fn blank b byte -> bool = b == 32 || b == 9 || b == 10

fn first b str -> int = {
  var i = 0
  while i < b.len && blank b[i] { i = i + 1 }
  i
}

fn last b str -> int = {
  var i = b.len
  while i > 0 && blank b[i - 1] { i = i - 1 }
  i
}

-- Whether b has a line feed.
fn broken b str -> bool = {
  for c in b { if c == 10 then return true }
  false
}

-- Where the line of place i begins.
fn margin b str, i int -> int = {
  var m = i
  while m > 0 && b[m - 1] != 10 { m = m - 1 }
  m
}

-- How far the second line that has something on it is indented, or -1.
fn second b str -> int = {
  var i = first b
  while i < b.len && b[i] != 10 { i = i + 1 }
  let k = i + first b[i..b.len]
  if k == b.len then -1 else k - margin b k
}

-- Three backticks at place i.
fn fence b str, i int -> bool = i + 3 <= b.len && b[i] == 96 && b[i + 1] == 96 && b[i + 2] == 96

-- An answer without the code fence around it. The G model writes one around
-- code whatever it is told. One that the passage has too, or that is not
-- around the whole answer, is part of the text.
fn unfenced b str -> str = {
  let lo = first b
  let hi = last b
  if !fence b lo || fence passage (first passage) then return b
  var i = lo + 3
  while i < hi && b[i] != 10 { i = i + 1 }
  let body = std.ui.min (i + 1) hi
  while i < hi && !fence b i { i = i + 1 }
  if i + 3 != hi then return b
  if i > body && b[i - 1] == 10 then b[body..i - 1] else b[body..i]
}

-- The new text, with the space around it that a model leaves out or adds
-- unasked. Blank lines before it are the passage's, and so is what follows
-- its last line, unless both have a line feed there. The first line keeps the
-- indentation it was given. With none it gets the passage's, unless the
-- lines after it have moved too.
fn fit = {
  let body = unfenced answer[0..whole answer]
  let lo = first body
  let hi = std.ui.max lo (last body)
  if lo == hi then return say "The model gave no text."
  let before = first passage
  let after = last passage
  let edge = margin passage before
  let moved = second passage >= 0 && second body >= 0 && second passage != second body
  let lead = if margin body lo < lo || moved then body[margin body lo..lo] else passage[edge..before]
  let tail = if broken passage[after..passage.len] && broken body[hi..body.len] then body[hi..body.len] else passage[after..passage.len]
  if edge + lead.len + hi - lo + tail.len > document.LIMIT then return say "The new text would exceed 4096 bytes."
  var full = buffer document.LIMIT byte
  for b in passage[0..edge] { push full b }
  for b in lead { push full b }
  for b in body[lo..hi] { push full b }
  for b in tail { push full b }
  let _ = std.ui.set (ref field) text full
}

-- The draft still has the passage where the person selected it.
fn kept -> bool = start + passage.len <= document.field.len && controls.same document.text[start..start + passage.len] passage

-- The selection comes back. The kit dropped it when the panel took the keys.
fn cancel = {
  if kept () then controls.mark start (start + passage.len)
  close ()
}

fn replace = {
  if !kept () then say "The selected text has changed since." else if controls.replace start (start + passage.len) text[0..field.len] then close () else say "The file would exceed 4096 bytes."
  std.ui.again ()
}

-- ---- The window's part ----

fn selected -> str = document.text[std.ui.min document.field.anchor document.field.caret..std.ui.max document.field.anchor document.field.caret]
fn offered -> bool = phase == Closed && on () && first (selected ()) < (selected ()).len

-- The first line of the passage that has something on it.
fn line -> str = {
  let i = first passage
  var end = i
  while end < passage.len && passage[end] != 10 { end = end + 1 }
  passage[i..end]
}

fn panel = {
  use std.ui
  let now = phase
  if now == Closed then return
  ui.box { w = ui.FILL, gap = 8 } {
    ui.box { row = true, w = ui.FILL, gap = 8 } {
      ui.text "Rewrite" INK
      ui.box { w = ui.FILL } { ui.cut (line ()) DIM ui.Start }
    }
    if now == Asking then {
      ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
        if grab then {
          ui.grab ()
          grab = false
        }
        let entered = ui.latin.field 11 (ref wishfield) wish { w = ui.FILL, padx = 10, pady = 6, color = PAPER, radius = 6 } INK "What should change?" DIM (ui.latin.medium ()) { op _ bytes =>
          clip op bytes (ref wishfield) wish
        }
        if button 12 "Cancel" false then cancel ()
        if (button 13 "Rewrite" true || entered) && wishfield.len > 0 then begin ()
      }
      if note.len > 0 then ui.para note INK
    } else {
      if field.len > 0 || now == Ready then {
        let _ = ui.latin.field 14 (ref field) text { w = ui.FILL, maxh = ui.max 48 (ui.winh / 3), pad = 14, color = PAPER, radius = 6 } INK "" DIM (ui.latin.medium ()) { op _ bytes =>
          clip op bytes (ref field) text
        }
      }
      ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
        ui.box { w = ui.FILL } { ui.cut note DIM ui.Start }
        if now == Working then {
          if button 15 "Stop" false then stop ()
        } else {
          if button 16 "Discard" false then cancel ()
          if button 17 "Replace" true then replace ()
        }
      }
    }
  }
}
