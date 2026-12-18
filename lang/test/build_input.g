-- expect: ok
-- run: 1 0 0 100 80
-- run: 2 1 1 100 80
-- The Input (lang.md 2, "The ABI, generated"): a capability that came in
-- a message, held for as long as the cell is to hear what a person does,
-- and the records from std.input.events, each a struct sys_input.
-- Its run needs the Input in a slot of a message, as init's boot message
-- carries it to tests.framebuffer, and a script on Bedrock's line.
type Record = rec
  kind u32,
  code u32,
  value i32,
  x i32,
  y i32,
  reserved u32,
  time u64,
  logical u32,
  textsize u32,
  text arr 32 byte,
  more arr 160 byte,
  start u32,
  end u32
-- The Display and Input slots of sys_boot_message from init.
type Boot = rec
  kind u32,
  header arr 252 byte,
  display opt cap Display,
  input opt cap Input,
  unused arr 96 byte
fn main boot rchan Boot = {
  let records = std.input.events Record
  let first = try recv boot
  assert first.display
  var m = try recv boot
  assert m.input
  for _ in 0..2 {
    let r = try recv records
    print r.kind " " r.code " " r.value " " r.x " " r.y "\n"
  }
  if let input = m.input then {
    assert std.input.caret input (u32 1) (u32 2) (f32 0.25) (f32 0.5) (f32 0.1) (f32 0.25)
    assert !(std.input.caret input (u32 1) (u32 2) (f32 0) (f32 0) (f32 0.1) (f32 2))
  } else panic "missing input"
  exit 0
}
