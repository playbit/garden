-- Fixed examples for the picker and clock tests. Only the fields read
-- by the controls are populated. Nothing here checks or folds source.
type Item = rec
  name int,
  name_end int,
  signed bool,
  negative bool,
  magnitude u64,
  start int,
  end int,
  literal bool,
  reference int,
  reference_end int,
  line int

type Result = rec error buffer 256 byte, line int, items buffer 16 Item

fn read text str -> Result = {
  var r = Result { }
  if text.len == 0 then return r
  if data.same text "const OFFSET_MINUTES int = -8 * 60\n" then {
    push r.items Item { name = 6, name_end = 20, signed = true, negative = true, magnitude = 480, start = 27, end = 34, line = 1 }
    return r
  }
  if data.same text "const OFFSET_MINUTES int = -465\n" then {
    push r.items Item { name = 6, name_end = 20, signed = true, negative = true, magnitude = 465, start = 27, end = 31, literal = true, line = 1 }
    return r
  }
  if data.same text "-- mine\nconst HIGHLIGHT u32 = ACCENT\nconst ACCENT u32 = 42  -- keep\n" then {
    push r.items Item { name = 14, name_end = 23, magnitude = 42, start = 30, end = 36, reference = 30, reference_end = 36 }
    push r.items Item { name = 43, name_end = 49, magnitude = 42, literal = true, start = 56, end = 58 }
    return r
  }
  if data.same text "-- mine\nconst HIGHLIGHT u32 = ACCENT\nconst ACCENT u32 = 0xFFD400  -- keep\n" then {
    push r.items Item { name = 14, name_end = 23, magnitude = 0xFFD400, start = 30, end = 36, reference = 30, reference_end = 36 }
    push r.items Item { name = 43, name_end = 49, magnitude = 0xFFD400, literal = true, start = 56, end = 64 }
    return r
  }
  if data.same text "-- mine\nconst HIGHLIGHT u32 = 0xFFD400\nconst ACCENT u32 = 0xFFD400  -- keep\n" then {
    push r.items Item { name = 14, name_end = 23, magnitude = 0xFFD400, literal = true, start = 30, end = 38 }
    push r.items Item { name = 45, name_end = 51, magnitude = 0xFFD400, literal = true, start = 58, end = 66 }
    return r
  }
  if data.same text "-- mine\nconst HIGHLIGHT u32 = 0xABCDEF\nconst ACCENT u32 = 0xFFD400  -- keep\n" then {
    push r.items Item { name = 14, name_end = 23, magnitude = 0xABCDEF, literal = true, start = 30, end = 38 }
    push r.items Item { name = 45, name_end = 51, magnitude = 0xFFD400, literal = true, start = 58, end = 66 }
    return r
  }
  if data.same text "const WINDOW u32 = 0xFFFFFF\nconst TEXT u32 = 0x000000\nconst ACCENT u32 = 0xFFD400\nconst DESKTOP u32 = 0xDADFE2\nconst TITLE u32 = 0x3E4549\nconst SKY u32 = 0x8A9CA9\nconst HIGHLIGHT u32 = 0xFFD400\n" then {
    push r.items Item { name = 6, name_end = 12, magnitude = 0xFFFFFF, literal = true, start = 19, end = 27 }
    push r.items Item { name = 34, name_end = 38, magnitude = 0x000000, literal = true, start = 45, end = 53 }
    push r.items Item { name = 60, name_end = 66, magnitude = 0xFFD400, literal = true, start = 73, end = 81 }
    push r.items Item { name = 88, name_end = 95, magnitude = 0xDADFE2, literal = true, start = 102, end = 110 }
    push r.items Item { name = 117, name_end = 122, magnitude = 0x3E4549, literal = true, start = 129, end = 137 }
    push r.items Item { name = 144, name_end = 147, magnitude = 0x8A9CA9, literal = true, start = 154, end = 162 }
    push r.items Item { name = 169, name_end = 178, magnitude = 0xFFD400, literal = true, start = 185, end = 193 }
    return r
  }
  for c in "No fixture" { push r.error c }
  r
}
