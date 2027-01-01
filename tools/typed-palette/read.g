-- Appended to sys.compiler.unit in a private copy. One synchronous
-- read at a time. Publish only after checking the entire input.
type Result = enum#byte Checker#0 | Shape#1 | RGB#2 | Contrast#3 | Range#4 | OK#5

global status_read Result
global palette_read sys.home.look.Palette
global minutes_read int

fn read_one source str -> Result = {
  status_read = Checker
  palette_read = sys.home.look.Palette { }
  minutes_read = 0
  if source.len > 4096 then return Checker
  var data = buffer byte
  for _ in 0..4 { push data 0 }
  push data 6
  for _ in 0..3 { push data 0 }
  parse.put data "file.g"
  for i in 0..4 { push data (byte (u32 source.len >> u32 (8 * i) & 255)) }
  parse.put data source
  var s = snapshot.create snapshot.SPACES 0
  s.standalone = true
  var u = lex.Unit { }
  var p = parse.Parser { }
  var text = buffer byte
  var out = buffer byte
  if parse_files s data[0..data.len] u p text out != 0 then return Checker
  if s.definitions.len == 0 then return Shape
  var input = parse.Input { text[0..text.len], u.tokens[0..u.tokens.len] }
  if check_unit s p input "" false out != 0 then {
    print out[0..out.len]
    return Checker
  }
  status_read
}

fn publish p sys.home.look.Palette -> Result = {
  for i in 0..7 { if sys.home.appearance.color p i > 0xffffff then return RGB }
  if !trial.accept p then return Contrast
  palette_read = p
  OK
}
