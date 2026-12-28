-- run: short a longer replacement first longer than fifteen
-- run: 2 other longer than fifteen
type Box = rec name str, words arr 2 str
fn make x str -> Box = Box { name = x }
fn get box ref Box -> str = box.name
fn replace box ref Box, other Box, use_copy bool = {
  box = if use_copy then other else Box { name = "a different value" }
}

type Row = rec item Box, count int
fn update keep bool = {
  var box = make "before"
  replace box (make "unused") false
  assert box.name.len == 17 && box.name[2] == 100
  replace box (make "borrowed") true
  assert box.name.len == 8 && box.name[0] == 98
  var rows = buffer Row
  push rows Row { item = make "old" }
  rows[0] = Row { box, 42 }
  box.name = "changed"
  let saved = if keep then rows else buffer Row
  if keep then assert saved.len == 1 && saved[0].count == 42 && saved[0].item.name.len == 8 else assert saved.len == 0
}

type Scratch = rec label int, count int, values buffer int

fn reset scratch ref Scratch, label int = { scratch = Scratch { label = label } }

type Event = rec command opt arr byte

type Rest = rec text str, count int
global line Rest

-- A record built over itself reads its own old text.
fn shorten = {
  var rest = Rest { text = "word and the remaining text of the line" }
  rest = Rest { text = rest.text[5..rest.text.len], count = 1 }
  assert rest.text.len == 34 && rest.text[0] == 97 && rest.text[33] == 101
  line = Rest { text = "word and the remaining text of the line" }
  line = Rest { text = line.text[5..line.text.len], count = 1 }
  assert line.text.len == 34 && line.text[0] == 97 && line.text[33] == 101
}

fn main = {
  shorten ()
  var event = Event { }
  let message = Some (copy "ok")
  event.command = Some (try message)
  let command = try event.command
  assert command.len == 2 && command[1] == 107
  var scratch = Scratch { count = 3 }
  push scratch.values 4
  reset scratch 9
  assert scratch.label == 9 && scratch.count == 0 && scratch.values.len == 0
  push scratch.values 6
  assert scratch.values[0] == 6
  update false
  update true
  var box = make "short"
  let before = get box
  box.name = "a longer replacement"
  box.words[1] = "first longer than fifteen"
  let copybox = box
  box.words[1] = "replaced"
  print before " " box.name " " copybox.words[1] "\n"
  var rows = buffer Box
  push rows box
  push rows (make "other longer than fifteen")
  let save = rows
  trim rows
  push rows (make "changed")
  print save.len " " save[1].name "\n"
  var texts = buffer str
  push texts "123456789012345"
  push texts "1234567890123456"
  let first = texts[0]
  let second = texts[1]
  texts[0] = "new first"
  texts[1] = "new second"
  assert first.len == 15 && first[14] == 53
  assert second.len == 16 && second[15] == 54
  exit 0
}
