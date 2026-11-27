persist rows buffer Row in shared

fn observe out wchan int = {
  assert rows.len == 1 && rows[0].scores.len == 1
  let n = rows[0].note.len
  rows[0].note = "this child's private edit"
  try send out n
}
