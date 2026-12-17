-- run: short a longer replacement first longer than fifteen
-- run: 2 other longer than fifteen
type Box = rec name str, words arr 2 str
fn make x str -> Box = Box { name = x }
fn get box ref Box -> str = box.name
fn main = {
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
