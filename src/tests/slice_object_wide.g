-- A rewrite of slice_object's buffer into an extended row layout.
type Row = rec name str, scores slice i32, note str

persist rows buffer Row

fn main = {
  assert rows.len == 1 && rows[0].name.len == 32 && rows[0].scores.len == 1
  if rows[0].note.len == 0 then {
    rows[0].note = "a new field on the existing row"
    commit rows
  }
  let tx, rx = channel int
  let _ = try spawn cell reader.observe "reader" tx in shared
  assert try recv rx == rows[0].note.len
  print "upgraded row: " rows[0].name ", " rows[0].note "\n"
}
