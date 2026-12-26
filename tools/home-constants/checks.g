-- The runner appends one string per file, with the original LF bytes.
fn rejects text str = {
  let r = sys.home.checked.read text
  print r.error "\n"
  assert r.items.len == 0 && r.error.len != 0 && r.line > 0
  assert !std.ap.equal r.error "Checker unavailable"
}

fn main = {
  use sys.home.clock sys.home.appearance sys.home.look std.ap
  let winter = clock.parse CLOCK
  assert winter.problem == clock.Fine && winter.expression && winter.offset == -480
  assert ap.equal CLOCK[winter.start..winter.end] "-8 * 60"
  assert (clock.parse FORWARD).offset == -480
  assert (clock.parse RANGE).problem == clock.Range
  assert (clock.parse "const OFFSET_MINUTES int = -721").problem == clock.Range
  assert (clock.parse "const OFFSET_MINUTES int = -720").offset == -720
  assert (clock.parse "const OFFSET_MINUTES int = 840").offset == 840
  assert (clock.parse "const OFFSET_MINUTES int = -9223372036854775808").problem != clock.Fine
  assert (clock.parse "const OFFSET_MINUTE int = 0").problem == clock.Unknown
  assert (clock.parse "const OFFSET_MINUTES u32 = 0").problem == clock.WrongType
  assert (clock.parse "const HOURS int = 5").problem == clock.Absent
  let notes = "-- keep\nconst OFFSET_MINUTES int = -480  -- here\n"
  assert ap.equal (clock.compose notes 60) "-- keep\nconst OFFSET_MINUTES int = 60  -- here\n"
  assert ap.equal (clock.compose "const OFFSET_MINUTES int = (-8 * 60) -- note" 15) "const OFFSET_MINUTES int = 15 -- note"
  let p = look.Palette { 0x1E1E1E, 0xF0F0F0, 0x2F6FD0, 0x101418, 0xC8CDD2, 0x26323C, 0x00C8FF }
  assert appearance.same (appearance.parse APPEARANCE).palette p
  assert ap.equal (appearance.compose "" p appearance.EVERY) APPEARANCE
  let linked = appearance.parse REFERENCE
  assert linked.targets[6] == 2 && linked.palette.highlight == p.accent
  assert appearance.legible (appearance.parse ANNA).palette
  assert appearance.legible (appearance.parse BEN).palette
  let unreadable = appearance.parse MERGED
  assert unreadable.problem == appearance.Fine && !appearance.legible unreadable.palette
  assert (appearance.parse TYPE).problem == appearance.WrongType
  assert (appearance.parse COLOR).problem == appearance.Number
  assert (appearance.parse "const AKCENT u32 = 5").problem == appearance.Unknown
  assert (appearance.parse "const ACCENT u32 = 0xFFFFFF").palette.accent == 0xFFFFFF
  assert appearance.same (appearance.parse "-- no overrides").palette (look.builtin ())
  rejects CYCLE
  rejects FUNCTION
  rejects OVERFLOW
  rejects UNUSED
  rejects "const ACCENT u32 = 0\nconst ACCENT u32 = 1"
  rejects "const ACCENT u32 = -1"
  rejects "const ACCENT u32 = outside.COLOR"
  rejects "const ACCENT u32 = 5\nconst TEXT i32 = 4"
  rejects "global offset int"
  rejects "const OFFSET_MINUTES int = +60"
  rejects "const OFFSET_MINUTES int = ?"
  print "checks: ok\n"
}
